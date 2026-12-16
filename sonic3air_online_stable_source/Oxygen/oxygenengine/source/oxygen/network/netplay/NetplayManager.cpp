/*
*	Part of the Oxygen Engine / Sonic 3 A.I.R. software distribution.
*	Copyright (C) 2017-2026 by Eukaryot
*
*	Published under the GNU GPLv3 open source software license, see license.txt
*	or https://www.gnu.org/licenses/gpl-3.0.en.html
*/

#include "oxygen/pch.h"
#include "oxygen/network/netplay/NetplayManager.h"
#include "oxygen/network/netplay/NetplayClient.h"
#include "oxygen/network/netplay/NetplayHost.h"
#include "oxygen/network/netplay/NetplayModFingerprint.h"
#include "oxygen/network/netplay/NetplayAuth.h"
#include "oxygen/network/netplay/NetplayServerDefaults.h"
#include "oxygen/application/Configuration.h"
#include "oxygen/application/EngineMain.h"
#include "oxygen/network/EngineServerClient.h"
#include "oxygen/application/Application.h"
#include "oxygen/application/modding/ModManager.h"
#include "oxygen/simulation/EmulatorInterface.h"
#include "oxygen/simulation/Simulation.h"
#include "oxygen/simulation/CodeExec.h"
#include "oxygen/simulation/LemonScriptRuntime.h"
#include "oxygen/simulation/LogDisplay.h"

#ifndef _WIN32
	// The MSVC names of the case-insensitive string compares (used below) do not exist on other platforms, e.g. the web build
	#include <strings.h>
	#define _stricmp strcasecmp
	#define _strnicmp strncasecmp
#endif

#ifdef PLATFORM_WEB
	#include <emscripten.h>
#endif

#include "oxygen_netcore/base/TestHooks.h"
#include "oxygen_netcore/network/RelayProtocol.h"
#include "oxygen_netcore/serverclient/Packets.h"
#include "oxygen_netcore/serverclient/ProtocolVersion.h"

#include <algorithm>
#include <future>


#ifdef PLATFORM_WEB
// ---- Browser build: the tab in the background (see NetplayStallLogic.h) ----
// A browser stops the animation frames of a hidden tab and slows its timers down to about one per second (after some minutes to one per minute), and the game's main loop runs on
// animation frames. Two things keep a hidden tab's game going: a Web Worker (its timers are not slowed down in the browsers that were tried, see CLAUDE_HANDOFF.md) ticks the main loop while the
// tab is hidden, and the page tells the game at once when the tab goes away or comes back (the event handler runs even when nothing else does). Without ticks (?bgtick=off, or a browser that
// slows the worker as well) the others are told that this tab is away, and the hidden tab's title asks the player to return.
// The page's own state for the player and for the checks: globalThis.__s3tab = { hidden, banner, frame, netplay, bgtick, ticks }
EM_JS(void, s3web_tab_glue_install, (const char* returnTitlePtr, int returnTitleLen), {
	if (globalThis.__s3tabInstalled)
		return;
	globalThis.__s3tabInstalled = true;
	const returnTitle = new TextDecoder().decode(HEAPU8.subarray(returnTitlePtr, returnTitlePtr + returnTitleLen));
	const S = globalThis.__s3tab = { hidden: document.visibilityState === 'hidden', banner: "", frame: -1, netplay: false, bgtick: 'on', ticks: 0, title: document.title };
	try { const p = new URLSearchParams(location.search).get('bgtick'); if (p === 'off' || p === '0' || globalThis.S3AIR_BG_TICK === false) S.bgtick = 'off'; } catch (e) {}
	let worker = null;
	if (S.bgtick === 'on' && typeof Worker !== 'undefined' && typeof Blob !== 'undefined')
	{
		try
		{
			worker = new Worker(URL.createObjectURL(new Blob(['let id = 0; onmessage = (e) => { clearInterval(id); id = 0; if (e.data > 0) id = setInterval(() => postMessage(0), e.data); };'], { type: 'text/javascript' })));
			worker.onmessage = () => { if (S.hidden && S.netplay && Module._s3air_background_tick) { ++S.ticks; Module._s3air_background_tick(); } };
		}
		catch (e) { worker = null; S.bgtick = 'off'; console.log('Netplay (browser): no worker ticks for a hidden tab (' + e + ')'); }
	}
	const apply = () => {
		S.hidden = document.visibilityState === 'hidden';
		if (worker) worker.postMessage(S.hidden ? 33 : 0);
		if (S.hidden && S.netplay && !worker) document.title = returnTitle;
		else if (document.title === returnTitle) document.title = S.title;
		if (Module._s3air_netplay_tab_changed) Module._s3air_netplay_tab_changed(S.hidden ? 1 : 0);
	};
	document.addEventListener('visibilitychange', apply);
	if (S.hidden) apply();
});

EM_JS(void, s3web_tab_publish, (int frame, int netplay, const char* bannerPtr, int bannerLen), {
	const S = globalThis.__s3tab;
	if (!S)
		return;
	S.frame = frame;
	S.netplay = !!netplay;
	S.banner = (bannerLen > 0) ? new TextDecoder().decode(HEAPU8.subarray(bannerPtr, bannerPtr + bannerLen)) : "";
});

// Called by the page's worker while the tab is hidden: one pass of the game's main loop (what an animation frame does when the tab is visible)
extern "C" EMSCRIPTEN_KEEPALIVE void s3air_background_tick()
{
	if (FTX::System.valid())
		FTX::System->mainLoop();
}

// Called by the page's visibilitychange handler
extern "C" EMSCRIPTEN_KEEPALIVE void s3air_netplay_tab_changed(int hidden)
{
	if (NetplayManager::hasInstance())
		NetplayManager::instance().onLocalTabVisibility(hidden != 0);
}
#endif


#define USE_IPv6 false

// The same text in every platform's build of the same game version, see getActiveModsInfo
NetplayManager::NetplayManager() :
	mConnectionManager(&mUDPSocket, nullptr, *this, network::HIGHLEVEL_PROTOCOL_VERSION_RANGE),
	mExternalAddressQuery(mConnectionManager, USE_IPv6)
{
	mUseIPv6 = USE_IPv6;

	// Developer test: the host's input delay ("auto" or a number of frames)
	if (const char* delay = TestHooks::getEnv("S3AIR_NETPLAY_DELAY"))
		mInputDelaySetting = (_stricmp(delay, "auto") == 0) ? NetplayLobby::INPUT_DELAY_AUTO : NetplayLobby::clampDelaySetting(atoi(delay));

#if defined(DEBUG) && 0
	// Just for testing / debugging
	mConnectionManager.mDebugSettings.mSendingPacketLoss = 0.0f;
	mConnectionManager.mDebugSettings.mReceivingPacketLoss = 0.0f;
	mConnectionManager.mDebugSettings.mReceivingDelayAverage = 0.0f;
	mConnectionManager.mDebugSettings.mReceivingDelayVariance = 0.0f;
#endif
}

NetplayManager::~NetplayManager()
{
	closeConnections();
}

bool NetplayManager::setupAsHost(bool registerSessionAtServer, uint16 port, bool directSecret, bool allowRelay)
{
	if (!restartConnection(true, port) || nullptr == mNetplayHost)
		return false;
	mNetplayHost->setInputDelaySetting(mInputDelaySetting);
	if (const uint16 testPick = getCharacterPickFromEnvironment(); testPick != NetplayLobby::CHARACTER_NONE)
		setHostCharacterPick(testPick);		// Developer test switch: the host picks without a key press
	clearFailure();
	mTestCloseTimer = 0.0f;

	// Everybody who connects has to prove that they know the code: the secret comes either from the join code (direct IP connections) or from the session code
	mHostSecret = directSecret ? NetplayAuth::makeRandomSecret() : NetplayAuth::secretFromSession(mSessionID);
	NetplayAuth::prepareSecret(mHostSecret);		// The slow key stretching happens now, once, not when the first friend connects

	// A friend in the same network finds us directly with the code, without the game server
	//  -> Only a one way hash of the session ID goes over the network, so that somebody who merely listens to the broadcast does not learn the code
	if (!directSecret)
		mUDPSocket.setLanHostSession(NetplayAuth::lanTagFromSession(mSessionID));

	// A relay server is only used if the player set one up: friends who cannot reach this host directly can then still join through it
	if (!directSecret && allowRelay && isRelayConfigured())
		startRelay(UDPSocket::RelayRole::HOST);

	if (registerSessionAtServer)
	{
		mNetplayHost->registerAtServer();
	}
	return true;
}

std::string NetplayManager::getRelayServerSetting() const
{
	// The relay is the one that was set, or else the lobby server (which is the same program)
	std::string relay = getExplicitRelaySetting();
	if (relay.empty())
		relay = getLobbyServerSetting();
	return relay;
}

std::string NetplayManager::getExplicitRelaySetting() const
{
	// Developer test: a relay without touching the settings file
	if (const char* testRelay = TestHooks::getEnv("S3AIR_RELAY"))
		return testRelay;
#ifdef PLATFORM_WEB
	// Browser: the address in the page's link (...?relay=wss://relay.example.org) wins, then the one saved in the settings (typed in the lobby),
	// then the default that the web page's owner put into relay_config.js (S3AIR_RELAY_DEFAULT)
	static uint32 sCacheTicks = 0;
	static std::string sCache;
	static bool sCacheValid = false;
	if (sCacheValid && SDL_GetTicks() - sCacheTicks < 500)
		return sCache;		// (asking the page runs a bit of JavaScript: not for every frame)

	auto askPage = [](const char* script) -> std::string
	{
		const char* result = emscripten_run_script_string(script);
		return (nullptr != result) ? std::string(result) : std::string();
	};
	std::string result = askPage("(function(){try{return new URLSearchParams(location.search).get('relay')||'';}catch(e){return '';}})()");
	if (result.empty())
		result = Configuration::instance().mOnlineRelayServer;
	if (result.empty())
		result = askPage("(function(){try{return (typeof S3AIR_RELAY_DEFAULT==='string')?S3AIR_RELAY_DEFAULT:'';}catch(e){return '';}})()");
	sCache = result;
	sCacheTicks = SDL_GetTicks();
	sCacheValid = true;
	return result;
#else
	return Configuration::instance().mOnlineRelayServer;
#endif
}

void NetplayManager::setRelayServerSetting(const std::string& text)
{
	Configuration& configuration = Configuration::instance();
	if (configuration.mOnlineRelayServer == text)
		return;
	configuration.mOnlineRelayServer = text;
	configuration.saveSettings();
	RMX_LOG_INFO("Netplay: the relay server setting was changed" << (text.empty() ? " (cleared)" : ""));
}

std::string NetplayManager::getRelayDisplayName() const
{
	// Short text for the lobby: the host name only (never anything that looks like a password or a path)
	return getServerDisplayName(getRelayServerSetting());
}

std::string NetplayManager::getServerDisplayName(const std::string& text)
{
	// A WebSocket address (always in the browser, ws:// or wss:// in the Windows game) is shown as its host name only
	std::string url;
	if ((isBrowserBuild() || NetplayLobby::isWebSocketAddress(text)) && NetplayLobby::normalizeRelayWebSocketURL(text, url))
	{
		const size_t start = url.find("://") + 3;
		const size_t end = url.find_first_of("/?", start);
		return url.substr(start, (end == std::string::npos) ? std::string::npos : end - start);
	}
	return isBrowserBuild() ? std::string() : text;
}

bool NetplayManager::usesWebSocketServer() const
{
	return isBrowserBuild() || NetplayLobby::isWebSocketAddress(getEffectiveLobbyServer()) || NetplayLobby::isWebSocketAddress(getRelayServerSetting());
}

bool NetplayManager::resolveRelayAddress(SocketAddress& outAddress) const
{
	return resolveServerSetting(getRelayServerSetting(), outAddress);
}

bool NetplayManager::resolveServerSetting(const std::string& setting, SocketAddress& outAddress) const
{
#ifdef PLATFORM_WEB
	// Browser: the server is reached by a WebSocket URL, there is nothing to resolve (and no address that could be used for anything else)
	std::string url;
	if (!NetplayLobby::normalizeRelayWebSocketURL(setting, url))
		return false;
	UDPSocket::setRelayWebSocketURL(url);
	outAddress.set("websocket.relay", 1);

	// Direct connections: the page link (?p2p=off, ?stun=none or ?stun=stun:host:port,...) wins, then the settings; the page's owner can set S3AIR_STUN_SERVERS / S3AIR_P2P in relay_config.js
	auto askPage = [](const char* script) -> std::string
	{
		const char* result = emscripten_run_script_string(script);
		return (nullptr != result) ? std::string(result) : std::string();
	};
	const std::string p2pParam = askPage("(function(){try{return new URLSearchParams(location.search).get('p2p')||'';}catch(e){return '';}})()");
	const std::string pageP2P = askPage("(function(){try{return (typeof S3AIR_P2P==='boolean')?(S3AIR_P2P?'on':'off'):'';}catch(e){return '';}})()");
	bool direct = Configuration::instance().mOnlineDirectConnection;
	if (pageP2P == "off")
		direct = false;
	if (p2pParam == "off" || p2pParam == "0")
		direct = false;
	else if (p2pParam == "on" || p2pParam == "1")
		direct = true;
	std::string stun = askPage("(function(){try{return new URLSearchParams(location.search).get('stun')||'';}catch(e){return '';}})()");
	if (stun.empty())
	{
		stun = askPage("(function(){try{return (typeof S3AIR_STUN_SERVERS==='string')?S3AIR_STUN_SERVERS:'';}catch(e){return '';}})()");
		if (stun.empty())
			stun = Configuration::instance().mOnlineStunServers;
	}
	if (stun == "none")
		stun.clear();
	UDPSocket::setDirectConnectionConfig(direct, stun);
	return true;
#endif

	// Windows game: a server written as ws://... or wss://... is reached by a WebSocket, like in the browser (a relay on a free web host has no UDP); there is nothing to look
	// up here, the connection does that. Only call this on the game's thread for such a setting (the URL is handed over in a static, see UDPSocket::setRelayWebSocketURL).
	if (NetplayLobby::isWebSocketAddress(setting))
	{
		std::string url;
		if (!UDPSocket::isNativeWebSocketSupported() || !NetplayLobby::normalizeRelayWebSocketURL(setting, url))
			return false;
		UDPSocket::setRelayWebSocketURL(url);
		outAddress.set(UDPSocket::WEBSOCKET_RELAY_HOST, 1);
		return true;
	}

	// "host" or "host:port" (a name or an IPv4 address; a web address is accepted too, only its name is used)
	std::string host;
	int port = RelayProtocol::DEFAULT_PORT;
	if (!NetplayLobby::parseServerAddress(setting, host, port, RelayProtocol::DEFAULT_PORT))
		return false;

	std::string ip;
	if (!Sockets::resolveToIP(host, ip, false))
		return false;
	outAddress.set(ip, (uint16)port);
	return true;
}

bool NetplayManager::isRelayConfigured() const
{
	return !getRelayServerSetting().empty();
}

bool NetplayManager::startRelay(UDPSocket::RelayRole role)
{
	SocketAddress address;
	if (!resolveRelayAddress(address))
	{
		RMX_LOG_INFO("Netplay: the relay server setting is not usable (not a valid name or address), no relay is used");
		return false;
	}
	mRelayReadyLogged = false;
	mUDPSocket.startRelay(role, address, NetplayAuth::relayLobbyFromSession(mSessionID), NetplayAuth::relayKeyFromSession(mSessionID));
	RMX_LOG_INFO("Netplay: " << ((role == UDPSocket::RelayRole::HOST) ? "registering this lobby at the relay server" : "asking the relay server to let us in"));
	return true;
}

bool NetplayManager::beginRelayAsClient()
{
	return canUseRelayAsClient() && startRelay(UDPSocket::RelayRole::CLIENT);
}

std::string NetplayManager::getLobbyServerSetting() const
{
	// Developer test: a lobby server without touching the settings file ("none" = no lobby server at all)
	if (const char* testServer = TestHooks::getEnv("S3AIR_LOBBY_SERVER"))
		return (_stricmp(testServer, "none") == 0) ? std::string() : std::string(testServer);
	if (!Configuration::instance().mOnlineLobbyServer.empty())
		return Configuration::instance().mOnlineLobbyServer;
#ifdef PLATFORM_WEB
	return std::string();		// (the browser takes its server from the page, relay_config.js: whoever hosts the page decides)
#else
	// The built-in server is for players; the automated checks (test hooks on) never reach the internet unless a check names a server
	if (TestHooks::isEnabled())
		return std::string();
	return NetplayServerDefaults::DEFAULT_LOBBY_SERVER;
#endif
}

void NetplayManager::setLobbyServerSetting(const std::string& text)
{
	Configuration& configuration = Configuration::instance();
	if (configuration.mOnlineLobbyServer == text)
		return;
	configuration.mOnlineLobbyServer = text;
	configuration.saveSettings();
	RMX_LOG_INFO("Netplay: the lobby server setting was changed" << (text.empty() ? " (cleared)" : ""));
}

std::string NetplayManager::getEffectiveLobbyServer() const
{
#ifdef PLATFORM_WEB
	// Browser: the page's relay server is the lobby server
	return getRelayServerSetting();
#else
	std::string server = getLobbyServerSetting();
	if (server.empty())
		server = getExplicitRelaySetting();
	return server;
#endif
}

std::string NetplayManager::getLobbyServerDisplayName() const
{
	return getServerDisplayName(getEffectiveLobbyServer());
}

bool NetplayManager::isLobbyServerAddressUsable() const
{
	// Only what can be seen from the text (no name lookup): the lookup happens in the background when the directory starts
	const std::string text = getEffectiveLobbyServer();
	std::string url;
#ifdef PLATFORM_WEB
	return NetplayLobby::normalizeRelayWebSocketURL(text, url);
#else
	if (NetplayLobby::isWebSocketAddress(text))
		return UDPSocket::isNativeWebSocketSupported();
	return NetplayLobby::isPlausibleServerAddress(text);
#endif
}

void NetplayManager::setLobbyDirectoryInUse(bool inUse)
{
	mDirectoryInUse = inUse;
}

NetplayManager::LobbyServerState NetplayManager::getLobbyServerState() const
{
	if (!isLobbyServerConfigured())
		return LobbyServerState::NOT_SET;
	if (!isLobbyServerAddressUsable() || mDirectoryAddressState == DirectoryAddressState::BAD)
		return LobbyServerState::BAD_ADDRESS;
	if (mDirectoryAddressState != DirectoryAddressState::OK)
		return LobbyServerState::CONNECTING;
	switch (mLobbyDirectory.getStatus())
	{
		case LobbyDirectory::Status::READY:			return LobbyServerState::READY;
		case LobbyDirectory::Status::UNREACHABLE:
			if (mLobbyDirectory.isServerWithoutDirectory())
				return LobbyServerState::NO_LIST;
			return mLobbyDirectory.isWaitingForServer() ? LobbyServerState::WAKING : LobbyServerState::UNREACHABLE;
		default:									return LobbyServerState::CONNECTING;
	}
}

std::string NetplayManager::getCompatibilityKey(bool allowCached)
{
	const uint32 ticks = SDL_GetTicks();
	std::string inventory;
	if (allowCached)
	{
		auto add = [&inventory](const std::string& value)
		{
			inventory += std::to_string(value.size()) + ":" + value;
		};
		add(std::to_string(getNetplayBuildVersion()));
		for (const Mod* mod : ModManager::instance().getActiveMods())
		{
			add(mod->mUniqueID);
			add(mod->mModVersion);
			add(WString(mod->mFullPath).toStdString());
			for (const Mod::SettingCategory& category : mod->mSettingCategories)
				for (const Mod::Setting& setting : category.mSettings)
				{
					add(setting.mIdentifier);
					add(std::to_string(setting.mCurrentValue));
				}
			add("files");
			std::vector<rmx::FileIO::FileEntry> files;
			FTX::FileSystem->listFilesByMask(mod->mFullPath + L"/*", true, files);
			std::sort(files.begin(), files.end(), [](const rmx::FileIO::FileEntry& a, const rmx::FileIO::FileEntry& b)
			{
				return (a.mPath + a.mFilename) < (b.mPath + b.mFilename);
			});
			for (const auto& file : files)
			{
				add(WString(file.mPath + file.mFilename).toStdString());
				add(std::to_string(file.mSize));
				add(std::to_string(file.mTime));
			}
			add("end");
		}
	}
	// Recheck contents periodically for edits that preserve size and timestamp.
	// Explicit requests always read the contents.
	if (!allowCached || !mCompatCacheValid || inventory != mCompatInventory || ticks - mCompatCacheTicks >= 30000)
	{
		mCompatCache = NetplayModFingerprint::compatibilityHash(getActiveModsInfo());
		mCompatCacheTicks = ticks;
		mCompatInventory = inventory;
		mCompatCacheValid = true;
	}
	return mCompatCache;
}

void NetplayManager::startPublishingLobby(bool isPublic, const std::string& lobbyName)
{
	mPublishWanted = true;
	mLobbyDirectory.restartPatience();		// (a lobby that the player opens while the server does not answer gets its own waiting time)
	mPublishIsPublic = isPublic;
	mPublishName = lobbyName;
	mPublishInfoTimer = 0.0f;
	mLobbyDirectory.stopPublishing(false);
	RMX_LOG_INFO("Netplay: this lobby is to be " << (isPublic ? "listed publicly" : "kept private (code only)") << " at the lobby server");
	if (isPublic)
		forbidDirectConnectionsInLobby("this lobby is on the public list");
}

void NetplayManager::forbidDirectConnectionsInLobby(const char* why)
{
	// Anybody can join a lobby on the public list, and a direct connection shows each player's IP address to the other one: there everything goes through the relay
	if (!mUDPSocket.isDirectAllowedInLobby())
		return;
	mUDPSocket.setDirectAllowedInLobby(false);
	if (isBrowserBuild() && UDPSocket::isDirectConnectionEnabled())
		RMX_LOG_INFO("Netplay: no direct connections in this lobby (" << why << "): everything goes through the relay server, no player sees another one's IP address");
}

void NetplayManager::stopPublishingLobby()
{
	if (mPublishWanted || mLobbyDirectory.isPublishing())
		mLobbyDirectory.stopPublishing(true);
	mPublishWanted = false;
}

std::string NetplayManager::getPublishedLobbyCode() const
{
	return mLobbyDirectory.isPublished() ? mLobbyDirectory.getPublishedCode() : std::string();
}

void NetplayManager::startJoinViaLobbyServer(uint64 sessionID, bool listed)
{
	// A lobby that the lobby server knows is also known to its relay, which is the way in: the game server of the matchmaking service is not asked
	mSessionID = sessionID;
	startJoinViaRelayOnly();
	// (Right after the start, before the first update: a direct connection is only ever offered from an update)
	if (listed)
		forbidDirectConnectionsInLobby("the lobby is on the public list");
}

void NetplayManager::updateLobbyDirectory(float deltaSeconds)
{
	const bool wanted = mDirectoryInUse || mPublishWanted;
	const std::string server = wanted ? getEffectiveLobbyServer() : std::string();
	if (!wanted || server.empty() || !isLobbyServerAddressUsable())
	{
		if (!mDirectoryServer.empty() || mLobbyDirectory.isStarted())
		{
			mLobbyDirectory.stop();
			mDirectoryServer.clear();
			mDirectoryAddressState = DirectoryAddressState::NONE;
		}
		if (wanted && !server.empty())
			mDirectoryAddressState = DirectoryAddressState::BAD;
		else if (!wanted)
			mDirectoryAddressState = DirectoryAddressState::NONE;
		return;
	}

	if (server != mDirectoryServer)
	{
		// (Re)start for this address. The name is looked up in the background: a lookup can take seconds when there is no connection, and the menu must not freeze.
		// (Only a directory that runs is stopped: a list or lookup that the menu asked for before the first start must stay queued.)
		if (mLobbyDirectory.isStarted())
			mLobbyDirectory.stop();
		mDirectoryServer = server;
		mDirectoryAddressState = DirectoryAddressState::RESOLVING;
		if (isBrowserBuild() || NetplayLobby::isWebSocketAddress(server))
		{
			// A WebSocket server (always in the browser; ws:// or wss:// in the Windows game): nothing to look up first, the connection does that.
			// Such a server is often a free web host that sleeps: it is given a minute to wake up (see LobbyDirectory.h)
			SocketAddress address;
			if (resolveServerSetting(server, address))
			{
				mDirectoryAddressState = DirectoryAddressState::OK;
				mLobbyDirectory.setPatienceSeconds(SERVER_WAKE_SECONDS);
				mLobbyDirectory.start(address);
				RMX_LOG_INFO("Netplay: connecting to the lobby server (WebSocket)");
			}
			else
			{
				mDirectoryAddressState = DirectoryAddressState::BAD;
			}
		}
	#ifndef PLATFORM_WEB
		else
		{
			mDirectoryResolve = std::async(std::launch::async, [this, server]() -> std::pair<bool, SocketAddress>
			{
				SocketAddress address;
				const bool ok = resolveServerSetting(server, address);
				return std::make_pair(ok, address);
			});
		}
	#endif
	}

#ifndef PLATFORM_WEB
	if (mDirectoryAddressState == DirectoryAddressState::RESOLVING && mDirectoryResolve.valid() && mDirectoryResolve.wait_for(std::chrono::seconds(0)) == std::future_status::ready)
	{
		const std::pair<bool, SocketAddress> result = mDirectoryResolve.get();
		if (result.first)
		{
			mDirectoryAddressState = DirectoryAddressState::OK;
			mLobbyDirectory.start(result.second);
			RMX_LOG_INFO("Netplay: connecting to the lobby server");
		}
		else
		{
			mDirectoryAddressState = DirectoryAddressState::BAD;
			RMX_LOG_INFO("Netplay: the lobby server's name could not be found");
		}
	}
#endif

	if (mDirectoryAddressState != DirectoryAddressState::OK)
		return;

	mLobbyDirectory.update(deltaSeconds);
	{
		static LobbyDirectory::Status lastStatus = LobbyDirectory::Status::OFF;
		if (mLobbyDirectory.getStatus() != lastStatus)
		{
			lastStatus = mLobbyDirectory.getStatus();
			RMX_LOG_INFO("Netplay: the lobby server is now " << ((lastStatus == LobbyDirectory::Status::READY) ? "ready" : ((lastStatus == LobbyDirectory::Status::UNREACHABLE) ? "not reachable" : "being contacted")));
		}
	}

	{
		static std::string lastCode;
		const std::string code = getPublishedLobbyCode();
		if (code != lastCode)
		{
			lastCode = code;
			if (!code.empty())
				RMX_LOG_INFO("Netplay: the lobby server listed this lobby, lobby code " << code);
		}
	}

	// Publishing: the lobby that this game hosts, with the numbers that the list shows
	if (mPublishWanted)
	{
		if (nullptr == mNetplayHost)
		{
			stopPublishingLobby();
			return;
		}
		mPublishInfoTimer -= deltaSeconds;
		if (mPublishInfoTimer <= 0.0f && mUDPSocket.getRelayRole() == UDPSocket::RelayRole::HOST && mUDPSocket.getRelayLobby() != 0)
		{
			mPublishInfoTimer = 1.0f;
			DirectoryProtocol::PublishInfo info;
			info.mRelayLobby = mUDPSocket.getRelayLobby();
			info.mRelayKey = mUDPSocket.getRelayKey();
			info.mHostSecret = mUDPSocket.getRelayHostSecret();
			info.mSessionID = mSessionID;
			info.mPublic = mPublishIsPublic;
			info.mInGame = (mNetplayHost->getHostState() == NetplayHost::HostState::GAME_RUNNING);
			info.mPlayers = (uint8)std::min(NetplayHost::MAX_PLAYERS, 1 + mNetplayHost->getConnectedClientCount());
			info.mMaxPlayers = (uint8)mNetplayHost->getMaxPlayers();
			info.mCompat = getCompatibilityKey(true);
			info.mName = mPublishName;
			info.mHostName = getLocalPlayerName();
			if (!mLobbyDirectory.isPublishing())
				mLobbyDirectory.startPublishing(info);
			else
				mLobbyDirectory.updatePublishInfo(info);
		}
	}
}

bool NetplayManager::setupAsHostWithSecret(uint16 port, uint64 secret)
{
	if (!setupAsHost(false, port, true))
		return false;
	mHostSecret = secret;
	NetplayAuth::prepareSecret(mHostSecret);
	return true;
}

void NetplayManager::startJoinViaServer()
{
	if (!restartConnection(false) || nullptr == mNetplayClient)
		return;
	clearFailure();

	mNetplayClient->setAuthSecret(NetplayAuth::secretFromSession(mSessionID));
	NetplayAuth::prepareSecret(NetplayAuth::secretFromSession(mSessionID));		// The slow key stretching happens now, once, not in the middle of the handshake
	mUDPSocket.setLanSearchSession(NetplayAuth::lanTagFromSession(mSessionID));
	mLanSearchTimer = 0.0f;
	mRelaySessionKnown = true;
	mNetplayClient->joinViaServer();
}

void NetplayManager::startJoinViaRelayOnly()
{
	if (!restartConnection(false) || nullptr == mNetplayClient)
		return;
	clearFailure();

	mNetplayClient->setAuthSecret(NetplayAuth::secretFromSession(mSessionID));
	NetplayAuth::prepareSecret(NetplayAuth::secretFromSession(mSessionID));		// The slow key stretching happens now, once, not in the middle of the handshake
	mRelaySessionKnown = true;
	mNetplayClient->joinViaRelayOnly();
}

void NetplayManager::startJoinIntroduced(uint64 sessionID, std::string_view ip, uint16 port)
{
	mSessionID = sessionID;
	if (!restartConnection(false) || nullptr == mNetplayClient)
		return;
	clearFailure();

	mNetplayClient->setAuthSecret(NetplayAuth::secretFromSession(mSessionID));
	NetplayAuth::prepareSecret(NetplayAuth::secretFromSession(mSessionID));		// The slow key stretching happens now, once, not in the middle of the handshake
	mRelaySessionKnown = true;
	mNetplayClient->connectDirectlyToHost(ip, port);
}

void NetplayManager::startJoinDirect(std::string_view ip, uint16 port, uint64 secret)
{
	if (!restartConnection(false) || nullptr == mNetplayClient)
		return;
	clearFailure();

	mNetplayClient->setAuthSecret(secret);
	NetplayAuth::prepareSecret(secret);		// The slow key stretching happens now, once, not in the middle of the handshake
	mNetplayClient->connectDirectlyToHost(ip, port);
}

std::string NetplayManager::getLocalPlayerName() const
{
	// Developer test: a name without touching the settings file
	if (const char* testName = TestHooks::getEnv("S3AIR_PLAYER_NAME"))
		return NetplayLobby::sanitizeName(testName);
	return NetplayLobby::sanitizeName(Configuration::instance().mOnlinePlayerName);
}

void NetplayManager::setLocalPlayerName(const std::string& name)
{
	Configuration& configuration = Configuration::instance();
	const std::string clean = NetplayLobby::sanitizeName(name);
	if (configuration.mOnlinePlayerName == clean)
		return;
	configuration.mOnlinePlayerName = clean;
	configuration.saveSettings();
	RMX_LOG_INFO("Netplay: the player name is now \"" << clean << "\"");

	// A friend tells the host right away, the host's lobby message goes out with its next update
	if (nullptr != mNetplayClient)
		mNetplayClient->sendLobbyReady(mNetplayClient->isLobbyReady());
}

void NetplayManager::setInputDelaySetting(int setting)
{
	mInputDelaySetting = NetplayLobby::clampDelaySetting(setting);
	if (nullptr != mNetplayHost)
		mNetplayHost->setInputDelaySetting(mInputDelaySetting);
}

std::string NetplayManager::getPlayerName(int slot) const
{
	if (nullptr != mNetplayHost && mNetplayHost->getHostState() != NetplayHost::HostState::FAILED)
		return mNetplayHost->getPlayerName(slot);
	if (nullptr != mNetplayClient && mNetplayClient->hasLobbyState())
		return mNetplayClient->getLobbyName(slot);
	return std::string();
}

int NetplayManager::getPlayerPingMs(int slot) const
{
	if (nullptr != mNetplayHost)
		return mNetplayHost->getPlayerPing(slot);
	if (nullptr != mNetplayClient && mNetplayClient->hasLobbyState())
		return mNetplayClient->getLobbyPing(slot);
	return -1;
}

const NetplayLobby::CharacterList& NetplayManager::getAvailableCharacters()
{
	// The extra characters are found by asking the game's script program which "ExtraChar.startup_charN" functions exist (nothing gets executed). The answer only
	// changes when the active mods change, so it is kept for a second at most.
	const uint32 now = SDL_GetTicks();
	if (!mCharacterListKnown || now - mCharacterListTicks > 1000)
	{
		mCharacterListKnown = true;
		mCharacterListTicks = now;
		std::vector<int> extras;
		LemonScriptRuntime& runtime = Application::instance().getSimulation().getCodeExec().getLemonScriptRuntime();
		if (runtime.hasValidProgram())
		{
			for (int slot = 1; slot <= 255; ++slot)
			{
				if (runtime.hasFunctionByName(lemon::FlyweightString("ExtraChar.startup_char" + std::to_string(slot))))
					extras.push_back(slot);
			}
		}
		// Developer test switch: after this many seconds the extra characters count as gone (as if their mod had been switched off), to see what the lobby does then
		if (const char* dropAfter = TestHooks::getEnv("S3AIR_CHARACTER_LIST_DROP"))
		{
			if ((double)now / 1000.0 > atof(dropAfter))
				extras.clear();
		}
		NetplayLobby::CharacterList list;
		list.setExtraSlots(extras);
		if (list != mCharacterList || !mCharacterListLogged)
		{
			std::string text;
			for (const int slot : list.getExtraSlots())
				text += " " + std::to_string(slot);
			RMX_LOG_INFO("Netplay: characters that can be picked: Sonic, Tails, Knuckles" << (list.getExtraSlots().empty() ? "" : ", extra characters in the slots:") << text);
			mCharacterList = list;
			mCharacterListLogged = true;
			mCharacterListChanged = true;
		}
	}
	return mCharacterList;
}

void NetplayManager::invalidateCharacterList()
{
	mCharacterListKnown = false;
}

int NetplayManager::getConfiguredPartyExtraSlot(int slot) const
{
	// The setting of the Drop-In Co-op mod that names the extra character of player 3 or 4 (it is still the default of that player)
	if (slot != 2 && slot != 3)
		return 0;
	const char* identifier = (slot == 2) ? "party_slot3" : "party_slot4";
	for (const Mod* mod : ModManager::instance().getActiveMods())
	{
		if (mod->mUniqueID != "dropin-coop")
			continue;
		for (const Mod::SettingCategory& category : mod->mSettingCategories)
			for (const Mod::Setting& setting : category.mSettings)
				if (setting.mIdentifier == identifier)
					return (int)setting.mCurrentValue;
	}
	return 0;
}

uint16 NetplayManager::getCharacterPickFromEnvironment() const
{
	// Developer test switch: "sonic", "tails", "knuckles", "menu", or "extraN" for the extra slot N
	const char* text = TestHooks::getEnv("S3AIR_CHARACTER");
	if (nullptr == text)
		return NetplayLobby::CHARACTER_NONE;
	if (_stricmp(text, "sonic") == 0)		return NetplayLobby::CHARACTER_SONIC;
	if (_stricmp(text, "tails") == 0)		return NetplayLobby::CHARACTER_TAILS;
	if (_stricmp(text, "knuckles") == 0)	return NetplayLobby::CHARACTER_KNUCKLES;
	if (_stricmp(text, "menu") == 0)		return NetplayLobby::CHARACTER_MENU;
	if (_strnicmp(text, "extra", 5) == 0)	return NetplayLobby::makeExtraCharacter(atoi(text + 5));
	if (_stricmp(text, "bad") == 0)			return 0x7777;		// (a pick that nobody may have, to test that the host refuses it)
	return NetplayLobby::CHARACTER_NONE;
}

void NetplayManager::setHostCharacterPick(uint16 pick)
{
	if (nullptr != mNetplayHost && mNetplayHost->arePicksLocked())
		return;
	bool adjusted = false;
	const uint16 accepted = NetplayLobby::sanitizeCharacterPick(0, pick, getAvailableCharacters(), mHostCharacterPick, &adjusted);
	if (accepted != mHostCharacterPick)
	{
		mHostCharacterPick = accepted;
		RMX_LOG_INFO("Netplay: the host plays as " << NetplayLobby::getCharacterName(accepted));
	}
	if (nullptr != mNetplayHost)
		mNetplayHost->onHostCharacterChanged();
}

bool NetplayManager::setSessionCharacters(const uint16 picks[4], bool strict, std::string* outProblem)
{
	// Strict (a friend, from the start message of the host): the picks are used exactly as they are, or not at all. The host decided them, and a pick that this computer
	// replaced by something else would make this game run another character than the others (the sync check does not cover them). That is a mod mismatch: it is refused.
	// Not strict (the host): what it fixes is made valid for this computer first, and what is sent to the friends is what the host really uses.
	if (strict && mSessionCharactersValid && memcmp(mSessionCharacters.mPicks, picks, sizeof(mSessionCharacters.mPicks)) == 0)
		return true;		// the same picks again (the host repairs our game state while we play): nothing to check, nothing changes

	invalidateCharacterList();		// read the installed extra characters right now, not what was cached a moment ago
	const NetplayLobby::CharacterList& list = getAvailableCharacters();
	int configured[4];
	for (int slot = 0; slot < 4; ++slot)
		configured[slot] = getConfiguredPartyExtraSlot(slot);

	bool allUsable = true;
	if (strict)
	{
		const int bad = NetplayLobby::findUnusableSessionPick(picks, list, configured);
		if (bad >= 0)
		{
			const bool programReady = Application::instance().getSimulation().getCodeExec().getLemonScriptRuntime().hasValidProgram();
			std::string problem = "The host picked " + NetplayLobby::getCharacterName(picks[bad]) + " for player " + std::to_string(bad + 1) + ", which this game cannot use";
			problem += NetplayLobby::isExtraCharacter(picks[bad]) ? (programReady ? " (that extra character is not installed here)." : " (the mods are still loading).") : ".";
			RMX_LOG_INFO("Netplay: refusing the start: " << problem);
			if (nullptr != outProblem)
				*outProblem = problem;
			return false;
		}
		for (int slot = 0; slot < 4; ++slot)
			mSessionCharacters.mPicks[slot] = picks[slot];
	}
	else
	{
		for (int slot = 0; slot < 4; ++slot)
		{
			bool adjusted = false;
			mSessionCharacters.mPicks[slot] = NetplayLobby::sanitizeCharacterPick(slot, picks[slot], list, NetplayLobby::defaultCharacterForSlot(slot, list, configured[slot]), &adjusted, configured[slot]);
			if (adjusted)
			{
				allUsable = false;
				RMX_LOG_INFO("Netplay: the character of player " << (slot + 1) << " (" << NetplayLobby::getCharacterName(picks[slot]) << ") is not available here, using " << NetplayLobby::getCharacterName(mSessionCharacters.mPicks[slot]));
			}
		}
	}
	mSessionCharactersValid = true;
	RMX_LOG_INFO("Netplay: characters of this game: player 1 " << NetplayLobby::getCharacterName(mSessionCharacters.mPicks[0]) << ", player 2 " << NetplayLobby::getCharacterName(mSessionCharacters.mPicks[1]) << ", player 3 " << NetplayLobby::getCharacterName(mSessionCharacters.mPicks[2]) << ", player 4 " << NetplayLobby::getCharacterName(mSessionCharacters.mPicks[3]));
	return allUsable;
}

void NetplayManager::clearSessionCharacters()
{
	mSessionCharactersValid = false;
}

void NetplayManager::reportFailure(NetplayFailure::Reason reason, const std::string& detail)
{
	mLastFailure = reason;
	mLastErrorMessage = NetplayFailure::getMessage(reason);
	if (!detail.empty())
		mLastErrorMessage += std::string("\n") + detail;
	if (isBrowserBuild() && (reason == NetplayFailure::Reason::VERSION_MISMATCH || reason == NetplayFailure::Reason::MOD_MISMATCH))
	{
		// In a browser the first thing to do about another version is to load the page again (an old copy of the page may be cached). The page has the co-op mod built in,
		// like the Windows game; any further mod must be the same on both sides.
		mLastErrorMessage = (reason == NetplayFailure::Reason::VERSION_MISMATCH) ? "This page and the host's game are different versions.\nReload the page: a new version is out. The host may need to reload too."
																				  : "This page and the host's game differ (another version, or mods).\nReload the page: a new version may be out. Extra mods must match too.";
	}
	RMX_LOG_INFO("Netplay failure: " << NetplayFailure::getName(reason) << (detail.empty() ? "" : " (") << detail << (detail.empty() ? "" : ")"));
}

void NetplayManager::clearFailure()
{
	mLastFailure = NetplayFailure::Reason::NONE;
	mLastErrorMessage.clear();
}

void NetplayManager::closeConnections()
{
	stopPublishingLobby();
	// The host and the client say goodbye to the other side when they are destroyed (so that a friend can tell the player right away that the host left, instead of waiting for a timeout):
	// that datagram needs the relay connection, so they go first and the relay is stopped afterwards (the other way round the goodbye was lost: a friend found out after 70 seconds)
	SAFE_DELETE(mNetplayHost);
	SAFE_DELETE(mNetplayClient);
	for (NetplayStall::AwayTracker& tracker : mPeerAway)
		tracker.reset();
	mUDPSocket.clearLan();
	clearSessionCharacters();
	mHostCharacterPick = NetplayLobby::CHARACTER_MENU;
	mUDPSocket.stopRelay();
	mRelaySessionKnown = false;
	mRelayReadyLogged = false;
	mExternalAddressQuery.reset();
	mUDPSocket.close();
}


// A short log of the online session, to find out what went wrong when something did (it is written next to the other game logs)
void NetplayManager::writeOnlineLog(float deltaSeconds)
{
	if (nullptr == mNetplayHost && nullptr == mNetplayClient)
		return;

	mOnlineLogTimer += deltaSeconds;
	if (mOnlineLogTimer < 5.0f)
		return;
	const float elapsed = mOnlineLogTimer;
	mOnlineLogTimer = 0.0f;

	const char* appdata = getenv("APPDATA");
	// Same-PC tests run two processes. Give them the same role suffix already
	// used by their main logs; otherwise each process truncates/overwrites the
	// other process's buffered stdio writes. Normal players keep online_log.txt.
	// (The suffix is a test switch: only honoured when the test hooks are enabled, and only plain file name characters.)
	std::string logName;
	if (const char* suffix = TestHooks::getEnv("S3AIR_LOGNAME"))
	{
		for (const char* p = suffix; *p != 0; ++p)
			if (isalnum((unsigned char)*p) || *p == '_' || *p == '-')
				logName += *p;
	}
#ifdef PLATFORM_WEB
	const std::string path = "/sonic3air/savedata/online_log" + logName + ".txt";		// (the browser's save data folder; there is no %APPDATA%)
#else
	const std::string path = std::string(appdata ? appdata : ".") + "/Sonic3AIR/online_log" + logName + ".txt";
#endif
	FILE* file = fopen(path.c_str(), mOnlineLogStarted ? "a" : "w");
	if (nullptr == file)
		return;
	mOnlineLogStarted = true;

	const uint32 frame = Application::instance().getSimulation().getFrameNumber();
	const float fps = (float)(frame - mOnlineLogLastFrame) / elapsed;
	mOnlineLogLastFrame = frame;

	// Which screen the game is on (game mode 0x0c is a level) and which zone and act, so that a check can tell a level from a menu
	EmulatorInterface& emulator = Application::instance().getSimulation().getEmulatorInterface();
	const int gameMode = emulator.readMemory8(0xfffff600);
	const int zoneAct = emulator.readMemory16(0xfffffe10);

	if (nullptr != mNetplayClient)
	{
		fprintf(file, "[friend] t=%us state=%d frame=%u fps=%.1f delay=%d frames, repairs=%d, last sync ok at frame %u, receiving game=%d, relay=%d, mode=%02x zone=%04x\n",
			(unsigned)(SDL_GetTicks() / 1000), (int)mNetplayClient->getState(), (unsigned)frame, fps, mNetplayClient->getCurrentLatency(),
			mNetplayClient->getDesyncCount(), (unsigned)mNetplayClient->getLastSyncOkFrame(), mNetplayClient->isReceivingGameState() ? 1 : 0, mNetplayClient->isUsingRelay() ? 1 : 0, gameMode, zoneAct);
#ifdef PLATFORM_WEB
		fprintf(file, "[p2p] t=%us transport=%s direct_in=%llu direct_out=%llu relay_in=%llu relay_out=%llu\n", (unsigned)(SDL_GetTicks() / 1000), (mUDPSocket.getDirectPeerCount() > 0) ? "p2p" : "relay",
			(unsigned long long)mUDPSocket.getDirectDatagramsIn(), (unsigned long long)mUDPSocket.getDirectDatagramsOut(), (unsigned long long)mUDPSocket.getRelayDatagramsIn(), (unsigned long long)mUDPSocket.getRelayDatagramsOut());
#endif
	}
	else
	{
		int latency = 0;
		int connected = 0;
		const int worstPing = mNetplayHost->getWorstPing();
		for (const auto* player : mNetplayHost->getPlayerConnections())
		{
			if (player->getState() == NetConnection::State::CONNECTED)
			{
				++connected;
				latency = std::max(latency, player->mCurrentLatency);
			}
		}
		fprintf(file, "[host] t=%us state=%d frame=%u fps=%.1f friends=%d, delay=%d frames, repairs=%d, inputdelay=%d, ping=%d, relayed=%d, mode=%02x zone=%04x\n",
			(unsigned)(SDL_GetTicks() / 1000), (int)mNetplayHost->getHostState(), (unsigned)frame, fps, connected, latency, mNetplayHost->getResyncCount(), mNetplayHost->getEffectiveInputDelay(), worstPing, mNetplayHost->getRelayedFriendCount(), gameMode, zoneAct);
#ifdef PLATFORM_WEB
		fprintf(file, "[p2p] t=%us transport=%s direct_in=%llu direct_out=%llu relay_in=%llu relay_out=%llu\n", (unsigned)(SDL_GetTicks() / 1000), (mUDPSocket.getDirectPeerCount() > 0) ? "p2p" : "relay",
			(unsigned long long)mUDPSocket.getDirectDatagramsIn(), (unsigned long long)mUDPSocket.getDirectDatagramsOut(), (unsigned long long)mUDPSocket.getRelayDatagramsIn(), (unsigned long long)mUDPSocket.getRelayDatagramsOut());
#endif
	}
	fclose(file);
}

void NetplayManager::updateConnections(float deltaSeconds)
{
	updateTabState(deltaSeconds);
	writeOnlineLog(deltaSeconds);
	updateLobbyDirectory(deltaSeconds);
	if (!mUDPSocket.isValid())
		return;

	mUDPSocket.updateRelay();
	mConnectionManager.updateConnectionManager();

	if (mUDPSocket.getRelayRole() != UDPSocket::RelayRole::NONE && mUDPSocket.isRelayReady() != mRelayReadyLogged)
	{
		mRelayReadyLogged = mUDPSocket.isRelayReady();
		RMX_LOG_INFO("Netplay: " << (mRelayReadyLogged ? ((mUDPSocket.getRelayRole() == UDPSocket::RelayRole::HOST) ? "the relay server knows this lobby" : "the relay server let us in") : "the relay server does not answer (any more)"));
	}

	mExternalAddressQuery.updateQuery(deltaSeconds);

	if (nullptr != mNetplayHost)
	{
		mNetplayHost->updateConnection(deltaSeconds);

		// Developer test: the host closes its lobby a few seconds after the first friend got in, to see how the friend reacts
		if (const char* closeAfter = TestHooks::getEnv("S3AIR_NETPLAY_CLOSE_AFTER"))
		{
			if (mNetplayHost->getAuthenticatedCount() > 0)
			{
				mTestCloseTimer += deltaSeconds;
				if (mTestCloseTimer > (float)atoi(closeAfter))
				{
					RMX_LOG_INFO("Netplay host: (test) closing the lobby on purpose");
					closeConnections();
					return;
				}
			}
		}
	}
	// Joining with a code: first look for the host in the same network (that is the one case where the game server cannot help)
	if (nullptr != mNetplayClient
		&& (mNetplayClient->getState() == NetplayClient::State::CONNECT_TO_SERVER || mNetplayClient->getState() == NetplayClient::State::REGISTERED)
		&& nullptr == TestHooks::getEnv("S3AIR_NETPLAY_NO_LAN_DISCOVERY"))
	{
		SocketAddress found;
		if (mUDPSocket.takeLanFoundAddress(found))
		{
			RMX_LOG_INFO("Netplay client: found the host in the same network");
			mNetplayClient->connectDirectlyToHost(found.getIP(), found.getPort());
		}
		else
		{
			mLanSearchTimer -= deltaSeconds;
			if (mLanSearchTimer <= 0.0f)
			{
				mLanSearchTimer = 0.7f;
				mUDPSocket.sendLanSearchRequest(DEFAULT_HOST_PORT);
			}
		}
	}

	if (nullptr != mNetplayClient)
	{
		mNetplayClient->updateConnection(deltaSeconds);
	}
}

bool NetplayManager::onReceivedGameServerPacket(ReceivedPacketEvaluation& evaluation)
{
	if (nullptr != mNetplayHost)
	{
		if (mNetplayHost->onReceivedGameServerPacket(evaluation))
			return true;
	}
	if (nullptr != mNetplayClient)
	{
		if (mNetplayClient->onReceivedGameServerPacket(evaluation))
			return true;
	}
	return false;
}

bool NetplayManager::isGameSessionRunning() const
{
	if (nullptr != mNetplayHost)
		return mNetplayHost->getHostState() == NetplayHost::HostState::GAME_RUNNING && mNetplayHost->getAuthenticatedCount() > 0;
	if (nullptr != mNetplayClient)
		return mNetplayClient->getState() == NetplayClient::State::GAME_RUNNING;
	return false;
}

void NetplayManager::onPeerAway(int slot, bool away)
{
	if (slot < 0 || slot >= 4)
		return;
	if (mPeerAway[slot].mAway != away)
	{
		RMX_LOG_INFO("Netplay: the tab of player " << (slot + 1) << " is " << (away ? "in the background" : "back"));
	}
	mPeerAway[slot].onMessage(away);
}

bool NetplayManager::isPeerAway(int slot, float silentSeconds) const
{
	return (slot >= 0 && slot < 4) && mPeerAway[slot].isAway(silentSeconds);
}

void NetplayManager::onLocalTabVisibility(bool hidden)
{
#ifdef PLATFORM_WEB
	if (mTabHidden == hidden)
		return;
	mTabHidden = hidden;
	mAwayResendTimer = 0.0f;
	RMX_LOG_INFO("Netplay (browser): this tab is " << (hidden ? "hidden" : "visible again") << (nullptr != mNetplayHost || nullptr != mNetplayClient ? ", telling the other players" : ""));
	// Tell the others right away (this runs from the page's event handler, even if no frame is drawn): three times, an unreliable packet can get lost
	for (int k = 0; k < 3; ++k)
	{
		if (nullptr != mNetplayHost)
			mNetplayHost->sendAwayState(0, hidden);
		if (nullptr != mNetplayClient)
			mNetplayClient->sendAwayState(hidden);
	}
#endif
}

void NetplayManager::updateTabState(float deltaSeconds)
{
#ifdef PLATFORM_WEB
	static bool glueInstalled = false;
	if (!glueInstalled)
	{
		glueInstalled = true;
		s3web_tab_glue_install(NetplayStall::RETURN_TO_TAB_TITLE, (int)strlen(NetplayStall::RETURN_TO_TAB_TITLE));
	}

	for (NetplayStall::AwayTracker& tracker : mPeerAway)
		tracker.update(deltaSeconds);

	const bool inSession = (nullptr != mNetplayHost || nullptr != mNetplayClient);
	if (!inSession)
	{
		mStallBanner.clear();
		mStallLogged.clear();
		LogDisplay::instance().setBannerDisplay(std::string());
		s3web_tab_publish((int)Application::instance().getSimulation().getFrameNumber(), 0, "", 0);
		return;
	}

	// A hidden tab that still runs says so again every second (a new friend, a lost packet)
	if (mTabHidden)
	{
		mAwayResendTimer += deltaSeconds;
		if (mAwayResendTimer >= NetplayStall::AWAY_RESEND_SECONDS)
		{
			mAwayResendTimer = 0.0f;
			if (nullptr != mNetplayHost)
				mNetplayHost->sendAwayState(0, true);
			if (nullptr != mNetplayClient)
				mNetplayClient->sendAwayState(true);
		}
	}

	// A frame that took long means that this tab was away itself: the messages that arrived meanwhile are not processed yet, so nobody is judged in the next moments
	if (deltaSeconds > 0.5f)
		mStallGrace = 3.0f;
	else
		mStallGrace = std::max(mStallGrace - deltaSeconds, 0.0f);

	std::vector<NetplayStall::Waiting> waiting;
	std::string dropped;
	if (mStallGrace <= 0.0f && !mTabHidden)
	{
		if (nullptr != mNetplayHost)
			mNetplayHost->collectStalledPlayers(waiting, dropped);
		else if (nullptr != mNetplayClient)
			mNetplayClient->collectStalledPlayers(waiting);
	}
	if (!dropped.empty())
	{
		mDropBanner = dropped;
		mDropBannerTimer = 10.0f;
	}
	mDropBannerTimer = std::max(mDropBannerTimer - deltaSeconds, 0.0f);

	std::string banner = NetplayStall::describeWaiting(waiting);
	if (banner.empty() && mDropBannerTimer > 0.0f)
		banner = mDropBanner;
	if (banner.empty() && nullptr != mNetplayClient && mNetplayClient->isReconnectingToGame())
		banner = "Connection lost. Reconnecting to your game...";
	if (banner.empty() && nullptr != mNetplayClient && mNetplayClient->hasFailed() && !mLastErrorMessage.empty() && Application::instance().getSimulation().isRunning())
	{
		// The game ended for this player (the host's tab stayed away for a minute, the connection could not be restored): the message stays on the screen of the stopped game
		banner = mLastErrorMessage;
		std::replace(banner.begin(), banner.end(), '\n', ' ');
	}

	// One log line when the notice changes (the text without its running seconds)
	const size_t cut = banner.rfind(" (");
	const std::string kind = (cut != std::string::npos && banner.back() == ')') ? banner.substr(0, cut) : banner;
	if (kind != mStallLogged)
	{
		mStallLogged = kind;
		if (kind.empty())
		{
			RMX_LOG_INFO("Netplay: the notice about a waiting player is gone");
		}
		else
		{
			RMX_LOG_INFO("Netplay: notice: " << kind);
		}
	}
	mStallBanner = banner;
	LogDisplay::instance().setBannerDisplay(banner);
	s3web_tab_publish((int)Application::instance().getSimulation().getFrameNumber(), 1, banner.c_str(), (int)banner.size());
#endif
}

bool NetplayManager::canBeginNextFrame(uint32 frameNumber)
{
	if (nullptr != mNetplayHost)
	{
		return mNetplayHost->canBeginNextFrame(frameNumber);
	}
	if (nullptr != mNetplayClient)
	{
		return mNetplayClient->canBeginNextFrame(frameNumber);
	}
	return true;
}

namespace
{
	// Developer debugging: with S3AIR_NETPLAY_DEBUG set, a fingerprint of the game memory gets written to a file every few frames
	//  -> Comparing the files of the host and the client shows whether (and when) their games stopped being identical
	void writeDebugFingerprint(bool isHost, uint32 frameNumber)
	{
		static const bool enabled = (nullptr != TestHooks::getEnv("S3AIR_NETPLAY_DEBUG"));
		if (!enabled || (frameNumber % 30) != 0)
			return;

		const uint8* ram = Application::instance().getSimulation().getEmulatorInterface().getRam();
		uint32 hash = rmx::startFNV1a_32();
		hash = rmx::addToFNV1a_32(hash, ram, 0x10000);

		if (nullptr != TestHooks::getEnv("S3AIR_NETPLAY_DUMP"))
		{
			const std::string dumpPath = std::string(getenv("APPDATA") ? getenv("APPDATA") : ".") + "/Sonic3AIR/dbg_" + (isHost ? "host_" : "client_") + std::to_string(frameNumber) + ".bin";
			FILE* dumpFile = fopen(dumpPath.c_str(), "wb");
			if (nullptr != dumpFile) { fwrite(ram, 1, 0x10000, dumpFile); fclose(dumpFile); }
		}

		static FILE* file = nullptr;
		static bool fileIsHost = false;
		if (nullptr == file || fileIsHost != isHost)
		{
			if (nullptr != file)
				fclose(file);
			const std::string path = std::string(getenv("APPDATA") ? getenv("APPDATA") : ".") + (isHost ? "\\Sonic3AIR\\netsync_host.txt" : "\\Sonic3AIR\\netsync_client.txt");
			file = fopen(path.c_str(), "a");
			fileIsHost = isHost;
		}
		if (nullptr != file)
		{
			fprintf(file, "%u %08x\n", frameNumber, hash);
			fflush(file);
		}
	}
}

void NetplayManager::onFrameUpdate(ControlsIn& controlsIn, uint32 frameNumber)
{
	// Tell the game scripts about the role of this computer: 0 = not playing online, 1 = host (shows player 1), 2 = friend (shows player 2)
	//  -> This is a place in the shared memory, so it is not part of the game state that gets compared between the computers
	{
		uint8 role = 0;
		if (nullptr != mNetplayClient && mNetplayClient->getState() == NetplayClient::State::GAME_RUNNING)
			role = mNetplayClient->getPlayerIndex() + 1;
		else if (nullptr != mNetplayHost && mNetplayHost->getHostState() == NetplayHost::HostState::GAME_RUNNING)
			role = 1;
		// Developer test switch: pretend to be online with a certain role
		static const char* forced = TestHooks::getEnv("S3AIR_FORCE_ROLE");
		if (nullptr != forced)
			role = (uint8)atoi(forced);
		Application::instance().getSimulation().getEmulatorInterface().writeMemory8(ROLE_ADDRESS, role);
	}

	// The characters of the four players, fixed when the game started, for the game scripts: also shared memory, so that every computer's scripts see the same
	// numbers in every frame (they came from the host in the start message). Not part of the compared game state; the scripts use them to set up the players.
	{
		EmulatorInterface& emulatorInterface = Application::instance().getSimulation().getEmulatorInterface();
		const bool gameRunning = (nullptr != mNetplayClient && mNetplayClient->getState() == NetplayClient::State::GAME_RUNNING) ||
								 (nullptr != mNetplayHost && mNetplayHost->getHostState() == NetplayHost::HostState::GAME_RUNNING);
		if (gameRunning && mSessionCharactersValid)
		{
			emulatorInterface.writeMemory8(PICKS_ADDRESS, 1);
			for (int slot = 0; slot < 4; ++slot)
			{
				emulatorInterface.writeMemory8(PICKS_ADDRESS + 2 + slot * 2, (uint8)(mSessionCharacters.mPicks[slot] & 0xff));
				emulatorInterface.writeMemory8(PICKS_ADDRESS + 3 + slot * 2, (uint8)(mSessionCharacters.mPicks[slot] >> 8));
			}
		}
		else
		{
			emulatorInterface.writeMemory8(PICKS_ADDRESS, 0);
			setSessionPlayerMask(0);
		}
	}

	if (nullptr != mNetplayHost || nullptr != mNetplayClient)
	{
		writeDebugFingerprint(nullptr != mNetplayHost, frameNumber);
	}

	if (nullptr != mNetplayHost)
	{
		mNetplayHost->onFrameUpdate(controlsIn, frameNumber);
	}
	if (nullptr != mNetplayClient)
	{
		mNetplayClient->onFrameUpdate(controlsIn, frameNumber);
	}
}

void NetplayManager::setSessionPlayerMask(uint8 mask)
{
	Application::instance().getSimulation().getEmulatorInterface().writeMemory8(PLAYER_MASK_ADDRESS, (uint8)(mask & 0x0f));
}

NetConnection* NetplayManager::createNetConnection(ConnectionManager& connectionManager, const SocketAddress& senderAddress)
{
	if (nullptr != mNetplayHost)
	{
		// Accept incoming connection
		return mNetplayHost->createNetConnection(senderAddress);
	}
	else
	{
		// Reject connection
		return nullptr;
	}
}

void NetplayManager::destroyNetConnection(NetConnection& connection)
{
	if (nullptr != mNetplayHost)
	{
		mNetplayHost->destroyNetConnection(connection);
	}

	delete &connection;
}

bool NetplayManager::onReceivedConnectionlessPacket(ConnectionlessPacketEvaluation& evaluation)
{
	if (mExternalAddressQuery.onReceivedConnectionlessPacket(evaluation))
		return true;

	if (nullptr != mNetplayClient)
	{
		mNetplayClient->onReceivedConnectionlessPacket(evaluation);
	}

	return false;
}

bool NetplayManager::onReceivedPacket(ReceivedPacketEvaluation& evaluation)
{
	if (nullptr != mNetplayHost)
	{
		return mNetplayHost->onReceivedPacket(evaluation);
	}
	if (nullptr != mNetplayClient)
	{
		return mNetplayClient->onReceivedPacket(evaluation);
	}
	return false;
}

bool NetplayManager::restartConnection(bool asHost, uint16 hostPort)
{
	closeConnections();
	Sockets::startupSockets();

	const Sockets::ProtocolFamily protocolFamily = mUseIPv6 ? Sockets::ProtocolFamily::IPv6 : Sockets::ProtocolFamily::IPv4;
	if (asHost && hostPort != 0)
	{
		if (!mUDPSocket.bindToPort(hostPort, protocolFamily))
		{
			RMX_ASSERT(false, "UDP socket bind to port " << hostPort << " failed");
			return false;
		}
	}
	else
	{
		if (!mUDPSocket.bindToAnyPort(protocolFamily))
		{
			RMX_ERROR("Socket bind to any port failed", );
			return false;
		}
	}

	if (asHost)
	{
		mNetplayHost = new NetplayHost(mConnectionManager, *this);
	}
	else
	{
		mNetplayClient = new NetplayClient(mConnectionManager, *this);
	}

#ifndef PLATFORM_WEB
	// (the browser build never talks to the game server: it cannot send UDP, and the relay is its only way to other players)
	// Developer test: S3AIR_NO_SERVER keeps this game away from the game server completely (checks that need no matchmaking)
	if (nullptr == TestHooks::getEnv("S3AIR_NO_SERVER"))
		mExternalAddressQuery.startQuery();
#endif
	return true;
}


std::string NetplayManager::getActiveModsInfo()
{
	std::string result;
	for (const Mod* mod : ModManager::instance().getActiveMods())
	{
		// Mod versions are not always bumped when a mod is edited locally. Include
		// the active files and setting values so peers fail before the simulation
		// diverges when their character or level mod copies are different.
		std::vector<rmx::FileIO::FileEntry> files;
		FTX::FileSystem->listFilesByMask(mod->mFullPath + L"/*", true, files);
		std::sort(files.begin(), files.end(), [](const rmx::FileIO::FileEntry& a, const rmx::FileIO::FileEntry& b)
		{
			return (a.mPath + a.mFilename) < (b.mPath + b.mFilename);
		});

		std::vector<NetplayModFingerprint::File> fingerprintFiles;
		for (const rmx::FileIO::FileEntry& file : files)
		{
			std::wstring relativePath = file.mPath;
			if (relativePath.compare(0, mod->mFullPath.size(), mod->mFullPath) == 0)
				relativePath.erase(0, mod->mFullPath.size());
			relativePath += file.mFilename;
			const std::string relativePathUtf8 = WString(relativePath).toStdString();
			NetplayModFingerprint::File& fingerprintFile = fingerprintFiles.emplace_back();
			fingerprintFile.mRelativePath = relativePathUtf8;
			fingerprintFile.mReadable = FTX::FileSystem->readFile(file.mPath + file.mFilename, fingerprintFile.mContent);
		}

		const uint64 contentHash = NetplayModFingerprint::hashFiles(std::move(fingerprintFiles));
		result += mod->mUniqueID + "@" + mod->mModVersion + "#" + rmx::hexString(contentHash, 16);
		for (const Mod::SettingCategory& category : mod->mSettingCategories)
		{
			for (const Mod::Setting& setting : category.mSettings)
			{
				result += "/" + setting.mIdentifier + "=" + std::to_string(setting.mCurrentValue);
			}
		}
		result += ";";
	}
	// Use the same running app build and protocol identity as the start-game gate.
	// The numeric app version is shared by native and browser builds of the same game release.
	result += NetplayModFingerprint::compatibilityIdentity(getNetplayBuildVersion());
	return result;
}

uint32 NetplayManager::getNetplayBuildVersion()
{
	const uint32 appBuild = EngineMain::getDelegate().getAppMetaData().mBuildVersionNumber;
	return NetplayModFingerprint::effectiveBuildNumber(appBuild, nullptr != TestHooks::getEnv("S3AIR_NETPLAY_FAKE_BUILD"));
}

uint64 NetplayManager::getActiveModsDependencySignature()
{
	std::vector<NetplayModFingerprint::ModDependency> dependencies;
	for (const Mod* mod : ModManager::instance().getActiveMods())
	{
		NetplayModFingerprint::ModDependency& dependency = dependencies.emplace_back();
		dependency.mUniqueID = mod->mUniqueID;
		dependency.mVersion = mod->mModVersion;
		for (const Mod::SettingCategory& category : mod->mSettingCategories)
			for (const Mod::Setting& setting : category.mSettings)
				dependency.mSettings.emplace_back(setting.mIdentifier, (int)setting.mCurrentValue);
	}
	return NetplayModFingerprint::dependencySignature(dependencies);
}


uint32 NetplayManager::computeStateHash(uint32 frameNumber)
{
	const uint8* ram = Application::instance().getSimulation().getEmulatorInterface().getRam();
	static const bool dump = (nullptr != TestHooks::getEnv("S3AIR_NETPLAY_DUMP"));
	if (dump && frameNumber != 0)
	{
		// Developer debugging: write the game memory to a file, to find out which memory differs between host and client
		const char* appdata = getenv("APPDATA");
		const std::string path = std::string(appdata ? appdata : ".") + "/Sonic3AIR/ram_" + ((TestHooks::getEnv("S3AIR_NETPLAY") && 0 == strncmp(TestHooks::getEnv("S3AIR_NETPLAY"), "join", 4)) ? "client_" : "host_") + std::to_string(frameNumber) + ".bin";
		FILE* f = fopen(path.c_str(), "wb");
		if (nullptr != f) { fwrite(ram, 1, 0x10000, f); fclose(f); }
		uint32 nz = 0;
		for (int i = 0; i < 0x10000; ++i) nz += (ram[i] != 0);
		uint32 h2 = rmx::addToFNV1a_32(rmx::startFNV1a_32(), ram, 0x10000);
		FILE* g = fopen((std::string(appdata ? appdata : ".") + "/Sonic3AIR/hashlog_" + (TestHooks::getEnv("S3AIR_NETPLAY") && 0 == strncmp(TestHooks::getEnv("S3AIR_NETPLAY"), "join", 4) ? "client" : "host") + ".txt").c_str(), "a");
		if (nullptr != g) { fprintf(g, "frame %u nz %u hash %08x\n", frameNumber, nz, h2); fclose(g); }
	}
	uint32 hash = rmx::startFNV1a_32();
	return rmx::addToFNV1a_32(hash, ram, 0x10000);
}

