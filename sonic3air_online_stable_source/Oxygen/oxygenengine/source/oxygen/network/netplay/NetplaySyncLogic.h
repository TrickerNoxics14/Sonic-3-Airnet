/*
 * Part of the Oxygen Engine / Sonic 3 A.I.R. software distribution.
 * Copyright (C) 2017-2026 by Eukaryot
 *
 * Published under the GNU GPLv3 open source software license, see license.txt
 * or https://www.gnu.org/licenses/gpl-3.0.en.html
 */

#pragma once

#include <algorithm>
#include <limits>
#include <map>

#include <rmxbase.h>

namespace NetplaySync
{
	// The sender uses fixed-size chunks except for the final chunk. Requiring
	// this layout makes a count of unique offsets sufficient to prove coverage.
	static const uint32 JOIN_CHUNK_SIZE = 1000;
	inline bool isValidJoinChunk(uint32 totalSize, uint32 offset, size_t length)
	{
		return totalSize > 0 && offset < totalSize && offset % JOIN_CHUNK_SIZE == 0 &&
			length == std::min<uint32>(JOIN_CHUNK_SIZE, totalSize - offset);
	}

	// How many input frames a packet for `frameNumber` may carry: the host keeps its newest 30, but a packet cannot hold more frames than there are frame numbers up to its own
	// (frameNumber + 1), or the client refuses it as invalid. That counts right after a game starts over at frame 0 or 1: the history of the game before it must not be sent.
	static const size_t MAX_INPUT_HISTORY_FRAMES = 30;
	inline size_t framesToSend(size_t historySize, uint32 frameNumber)
	{
		return (size_t)std::min<uint64>(std::min<uint64>(historySize, MAX_INPUT_HISTORY_FRAMES), (uint64)frameNumber + 1);
	}

	inline bool matchesLoadedState(uint32 expectedFrame, uint32 expectedHash, uint32 frame, uint32 hash)
	{
		return expectedFrame == frame && expectedHash == hash;
	}

	enum class FrameHistoryStatus
	{
		COMPLETE,
		INCOMPLETE,
		INVALID
	};

	struct FrameHistoryDecision
	{
		FrameHistoryStatus mStatus = FrameHistoryStatus::INVALID;
		uint32 mFirstFrameNumber = 0;
		uint32 mFramesToAppend = 0;
		uint32 mNextFrameNumber = 0;
	};

	// A packet's history must cover every frame from the client's next expected
	// input through the packet's newest frame. Never let a caller advance across
	// an input-history hole merely because newer inputs arrived.
	inline FrameHistoryDecision evaluateFrameHistory(uint32 nextExpectedFrame, uint32 packetLastFrame, size_t packetFrameCount)
	{
		FrameHistoryDecision result;
		result.mNextFrameNumber = nextExpectedFrame;

		if (packetLastFrame < nextExpectedFrame || packetLastFrame == std::numeric_limits<uint32>::max()
			|| packetFrameCount > (uint64)packetLastFrame + 1)
			return result;

		const uint64 framesNeeded = (uint64)packetLastFrame - nextExpectedFrame + 1;
		if (packetFrameCount == 0 || (uint64)packetFrameCount < framesNeeded)
		{
			result.mStatus = FrameHistoryStatus::INCOMPLETE;
			return result;
		}

		result.mStatus = FrameHistoryStatus::COMPLETE;
		result.mFirstFrameNumber = nextExpectedFrame;
		result.mFramesToAppend = (uint32)framesNeeded;
		result.mNextFrameNumber = packetLastFrame + 1;
		return result;
	}

	inline bool canRunFrame(bool gameRunning, bool receivingJoinState, bool awaitingRepair, uint32 frameNumber, uint32 nextReceivedFrame)
	{
		return gameRunning && !receivingJoinState && !awaitingRepair && frameNumber < nextReceivedFrame;
	}

	inline bool canAcceptInputHistory(bool receivingJoinState, bool awaitingRepair)
	{
		return !receivingJoinState && !awaitingRepair;
	}

	inline bool shouldSendRepairRequest(bool awaitingRepair, uint32 nowTicks, uint32 lastRequestTicks)
	{
		return !awaitingRepair || (uint32)(nowTicks - lastRequestTicks) >= 10000;
	}

	struct StateHashPair
	{
		uint32 mFrameNumber = 0;
		uint32 mHostHash = 0;
		uint32 mLocalHash = 0;
	};

	// UDP can deliver the host's frame hash before or after the local simulation
	// reaches that frame. Keep both sides until they can be compared either way.
	class StateHashPairer
	{
	public:
		static const size_t MAX_PENDING_HASHES = 16;

		bool addLocal(uint32 frameNumber, uint32 hash, StateHashPair& outPair)
		{
			return add(mLocalHashes, mHostHashes, frameNumber, hash, true, outPair);
		}

		bool addHost(uint32 frameNumber, uint32 hash, StateHashPair& outPair)
		{
			return add(mHostHashes, mLocalHashes, frameNumber, hash, false, outPair);
		}

		bool findHost(uint32 frameNumber, uint32& outHash) const
		{
			const auto it = mHostHashes.find(frameNumber);
			if (it == mHostHashes.end())
				return false;
			outHash = it->second;
			return true;
		}

		void clear()
		{
			mHostHashes.clear();
			mLocalHashes.clear();
		}

	private:
		static bool add(std::map<uint32, uint32>& destination, std::map<uint32, uint32>& counterpart,
			uint32 frameNumber, uint32 hash, bool isLocal, StateHashPair& outPair)
		{
			destination[frameNumber] = hash;
			const auto it = counterpart.find(frameNumber);
			if (it != counterpart.end())
			{
				outPair.mFrameNumber = frameNumber;
				outPair.mLocalHash = isLocal ? hash : it->second;
				outPair.mHostHash = isLocal ? it->second : hash;
				counterpart.erase(it);
				destination.erase(frameNumber);
				return true;
			}

			while (destination.size() > MAX_PENDING_HASHES)
				destination.erase(destination.begin());
			return false;
		}

		std::map<uint32, uint32> mHostHashes;
		std::map<uint32, uint32> mLocalHashes;
	};
}
