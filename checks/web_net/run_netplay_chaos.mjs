#!/usr/bin/env node
// Seeded, replayable online stress run. Usage: node checks/web_net/run_netplay_chaos.mjs [seed] [seconds] [players]
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRelayServer } from '../relay_ws/server.mjs';
import { startHarness, sleep, defaultRomPath } from './harness.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const webDir = process.env.S3AIR_WEB_DIR ? path.resolve(process.env.S3AIR_WEB_DIR) : path.join(root, 'web_build');
const logDir = path.join(root, 'checks', 'last_logs');
const seed = Number.parseInt(process.argv[2] ?? '0x51a7c0de');
const seconds = Math.max(30, Math.min(600, Number.parseInt(process.argv[3] ?? '120')));
const players = Math.max(2, Math.min(4, Number.parseInt(process.argv[4] ?? '4')));
if (!Number.isSafeInteger(seed) || seed < 0 || seed > 0xffffffff) throw new Error('seed must be a 32-bit unsigned integer');
fs.mkdirSync(logDir, { recursive: true });

let rng = seed >>> 0;
function random() { rng ^= rng << 13; rng ^= rng >>> 17; rng ^= rng << 5; return (rng >>> 0) / 0x100000000; }
function randint(max) { return Math.floor(random() * max); }
function report(name, ok, detail = '') { console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${detail ? ` -- ${detail}` : ''}`); return ok; }
function parse(text) {
	return text.split('\n').flatMap(line => {
		const m = /^\[(friend|host)\] t=(\d+)s state=(\d+) frame=(\d+) fps=([\d.]+)/.exec(line);
		if (!m) return [];
		return [{ role:m[1], time:+m[2], state:+m[3], frame:+m[4], fps:+m[5], repairs:+(/repairs=(\d+)/.exec(line)?.[1] ?? 0), sync:+(/last sync ok at frame (\d+)/.exec(line)?.[1] ?? 0) }];
	});
}
async function startRelay() {
	const server = createRelayServer({ port:0, udp:false, bind:'127.0.0.1', statsSeconds:0 });
	const ports = await server.start();
	return { server, ports };
}
async function startGame(inst) {
	await inst.key('Return'); // start game from lobby
	await inst.waitLog(/Menu: main menu/, 20000);
	await sleep(700);
	await inst.keys(['Up','Up','Up','Return'], 500); // normal game
	await sleep(2500);
	await inst.key('Return'); // new game in first slot
	await inst.waitLog(/Ready to go/, 1000).catch(()=>{});
}

let relay, harness;
const allLogs = [];
try {
	relay = await startRelay();
	harness = await startHarness({ webDir, instances:players, seeds:Array.from({length:players},(_,i)=>(seed+i*37)&255), basePort:9560 });
	const peers = harness.instances;
	const query = `?relay=ws://127.0.0.1:${relay.ports.port}&p2p=off`;
	await Promise.all(peers.map(p=>p.openGame(harness.baseURL, query)));
	for (const p of peers) await p.waitLog(/Ready to go/,90000);
	await sleep(1200);
	await Promise.all(peers.map(p=>p.toMainMenu()));
	const host=peers[0], friends=peers.slice(1);
	await host.toLobby(); await host.createLobby();
	const hosted=await host.waitLog(/Lobby: screen HOSTING/,10000);
	const known=await host.waitLog(/the relay server knows this lobby/,20000);
	for (const [i,p] of friends.entries()) {
		await p.toLobby(); await p.openJoin();
		const codeLine=host.allLogs.find(x=>/lobby code (\d{6})/.test(x));
		const code=/lobby code (\d{6})/.exec(codeLine??'')?.[1];
		if (!code) throw new Error('host did not publish a lobby code');
		await p.type(code); await p.key('Return');
		const joined=await p.waitLog(/the host proved the code, player slot/,40000);
		if (!joined) throw new Error(`friend ${i+1} did not join`);
	}
	for (const p of friends) { await p.key('Return'); await sleep(300); }
	await sleep(1200); await host.key('Return');
	await host.waitLog(/Menu: main menu/,20000); await sleep(600);
	await host.keys(['Up','Up','Up','Return'],550); await sleep(3000);
	// The random keys must play a level: on a menu they back out to the lobby and press LEAVE LOBBY there, which is not what this run measures
	if (!(await host.startFromDataSelect())) throw new Error(`no level started from Data Select (game mode 0x${(await host.gameMode()).toString(16)})`);
	const loaded = [];
	for (const p of friends) loaded.push(await p.waitLog(/game state loaded, now at frame/,40000));
	report('setup: all peers load the game',!!(hosted&&known&&loaded.every(Boolean)),`players=${players} seed=${seed}`);

	const keys=['Left','Right','Up','Down','a','s','d','Space'];
	const started=Date.now(), end=started+seconds*1000;
	let actions=0, dropped=false;
	let relayRecovered=false;
	const schedule=[];
	while(Date.now()<end) {
		const batch=peers.map(async (p,i)=>{
			const key=keys[randint(keys.length)];
			const ms=30+randint(720);
			schedule.push({t:Date.now()-started,player:i+1,key,ms});
			actions++;
			await p.hold(key,ms);
		});
		await Promise.all(batch);
		if(!dropped && Date.now()-started > seconds*500) {
			dropped=true;
			host.forgetLogs();
			for(const ws of relay.server.wsConnections.values()) ws.terminate();
			const hostBack=await host.waitLog(/the relay server knows this lobby/,45000);
			const friendsBack=[];
			for(const p of friends) friendsBack.push(await p.waitLog(/the relay server let us in/,45000));
			const sessionsBack=await Promise.all(peers.slice(1).map(p=>p.waitLog(/reconnected and restored the existing session/,45000)));
			relayRecovered=!!hostBack&&friendsBack.every(Boolean)&&sessionsBack.every(Boolean);
			await sleep(800);
		}
	}
	await sleep(6000);
	const rows=[];
	for(const p of peers) rows.push(parse(await p.onlineLog()));
	const failures=[];
	if(!relayRecovered) failures.push('relay interruption did not restore the host and every friend to their prior session');
	report('relay drop restores all player sessions',relayRecovered,`dropped once near ${Math.floor(seconds/2)}s`);
	for(let i=0;i<rows.length;i++) {
		const last=rows[i].at(-1), maxRepairs=Math.max(0,...rows[i].map(r=>r.repairs));
		const ok=!!last&&last.frame>600&&maxRepairs===0&&(i===0||last.sync>=last.frame-360);
		if(!ok) failures.push(`P${i+1}: ${last?`frame ${last.frame}, repair ${maxRepairs}, sync ${last.sync}`:'no online log'}`);
		report(`peer ${i+1} remains in sync`,ok,last?`frame=${last.frame} fps=${last.fps} repairs=${maxRepairs} sync=${last.sync}`:'no log');
	}
	for(const p of peers) if(p.hasLog(/state differs from the host|EXC|assert|crash/i)) failures.push(`P${p.index+1}: error/desync/crash in browser console`);
	const output={seed,players,seconds,actions,relayDropAtMs:Math.floor(seconds*500),schedule,rows,failures,logs:peers.map(p=>p.allLogs.filter(x=>/Netplay|Lobby|EXC|assert/i.test(x)))};
	const out=path.join(logDir,`netplay-chaos-${seed.toString(16)}.json`);
	fs.writeFileSync(out,JSON.stringify(output,null,2));
	console.log(`${failures.length?'FAIL':'PASS'} chaos run seed=${seed} actions=${actions} duration=${seconds}s report=${out}`);
	if(failures.length) { console.error(failures.join('\n')); process.exitCode=1; }
} catch(e) { console.error(`CHAOS RUN FAILED seed=${seed}: ${e.stack??e}`); process.exitCode=1; }
finally { if(harness) await harness.close(); if(relay) await relay.server.stop(); }
