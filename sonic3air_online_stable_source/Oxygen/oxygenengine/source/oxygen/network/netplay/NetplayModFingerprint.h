/*
* Part of the Oxygen Engine / Sonic 3 A.I.R. software distribution.
* Copyright (C) 2017-2026 by Eukaryot
*
* Published under the GNU GPLv3 open source software license, see license.txt
* or https://www.gnu.org/licenses/gpl-3.0.en.html
*/

#pragma once

#include <rmxbase.h>

#include <algorithm>
#include <string>
#include <vector>

namespace NetplayModFingerprint
{
	// Keep the network revision in the shared identity; the app build number must
	// come from the running executable, not from a copy of the current version.
	static const char* const NETPLAY_COMPATIBILITY_ID = "airnet-2";

	inline std::string normalizeRelativePath(std::string path)
	{
		std::replace(path.begin(), path.end(), '\\', '/');
		return path;
	}

	struct ModDependency
	{
		std::string mUniqueID;
		std::string mVersion;
		std::vector<std::pair<std::string, int>> mSettings;
	};

	inline uint64 dependencySignature(const std::vector<ModDependency>& dependencies)
	{
		uint64 hash = 14695981039346656037ull;
		auto add = [&hash](const std::string& value)
		{
			for (const uint8 byte : value) { hash ^= byte; hash *= 1099511628211ull; }
			const uint8 separator = 0; hash ^= separator; hash *= 1099511628211ull;
		};
		for (const ModDependency& mod : dependencies)
		{
			add(mod.mUniqueID); add(mod.mVersion);
			for (const auto& setting : mod.mSettings) { add(setting.first); add(std::to_string(setting.second)); }
		}
		return hash;
	}

	inline uint32 effectiveBuildNumber(uint32 appBuild, bool fakeDifferentBuild)
	{
		return appBuild + (fakeDifferentBuild ? 1u : 0u);
	}

	inline std::string compatibilityIdentity(uint32 appBuild, const char* netplayID = NETPLAY_COMPATIBILITY_ID)
	{
		return std::string("build:") + std::to_string(appBuild) + ":netplay:" + netplayID;
	}

	inline std::string compatibilityHash(const std::string& text)
	{
		uint64 hash = 14695981039346656037ull;
		for (const unsigned char byte : text)
		{
			hash ^= byte;
			hash *= 1099511628211ull;
		}
		const char* digits = "0123456789abcdef";
		std::string result(16, '0');
		for (int i = 15; i >= 0; --i)
		{
			result[i] = digits[hash & 15];
			hash >>= 4;
		}
		return result;
	}

	struct File
	{
		std::string mRelativePath;
		std::vector<uint8> mContent;
		bool mReadable = true;
	};

	inline uint64 hashFiles(std::vector<File> files)
	{
		for (File& file : files)
			file.mRelativePath = normalizeRelativePath(std::move(file.mRelativePath));
		std::sort(files.begin(), files.end(), [](const File& a, const File& b)
		{
			return a.mRelativePath < b.mRelativePath;
		});

		uint64 hash = 14695981039346656037ull;
		auto addBytes = [&hash](const void* data, size_t size)
		{
			const uint8* bytes = static_cast<const uint8*>(data);
			for (size_t i = 0; i < size; ++i)
			{
				hash ^= bytes[i];
				hash *= 1099511628211ull;
			}
		};

		for (const File& file : files)
		{
			addBytes(file.mRelativePath.data(), file.mRelativePath.size());
			const uint8 separator = 0;
			addBytes(&separator, sizeof(separator));

			const uint8 readable = file.mReadable ? 1 : 0;
			addBytes(&readable, sizeof(readable));
			if (!file.mReadable)
				continue;

			const uint64 size = file.mContent.size();
			for (int shift = 56; shift >= 0; shift -= 8)
			{
				const uint8 sizeByte = (uint8)(size >> shift);
				addBytes(&sizeByte, sizeof(sizeByte));
			}
			addBytes(file.mContent.data(), file.mContent.size());
		}
		return hash;
	}
}
