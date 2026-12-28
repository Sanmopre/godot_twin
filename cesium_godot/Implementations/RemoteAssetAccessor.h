#ifndef REMOTE_ASSET_ACCESSOR_H
#define REMOTE_ASSET_ACCESSOR_H

#include "TileDiskCache.h"

#include <CesiumAsync/IAssetAccessor.h>

#include <atomic>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

/// Counters of one tileset's downloads, since it was loaded.
struct RemoteAssetStats {
	std::atomic<int64_t> pending{ 0 }; ///< Asked for by the tileset and not answered yet
	std::atomic<uint64_t> requests{ 0 }; ///< Asked of the server, repeats included
	std::atomic<uint64_t> downloadedBytes{ 0 }; ///< Bodies received, as sent (compressed)
	std::atomic<uint64_t> cacheHits{ 0 }; ///< Answered from the disk without asking the server
	std::atomic<uint64_t> confirmed{ 0 }; ///< The server said the copy on disk is still good (304)
	std::atomic<uint64_t> usedOffline{ 0 }; ///< Due for a check, but the server did not answer: the copy was used
	std::atomic<uint64_t> retries{ 0 };
	std::atomic<uint64_t> failures{ 0 }; ///< Given up, or refused by the server (404, 401, ...)
	std::atomic<bool> serverReachable{ true };
};

/**
 * @brief Loads a tileset from a web server (http, https), with an optional cache on disk.
 *
 * A copy on disk is used without asking the server while it is younger than checkSeconds. After that, the server is
 * asked whether it changed (If-None-Match / If-Modified-Since). The root tileset.json is asked for at every start,
 * and when it changed, every copy older than that change is checked again. With the server unreachable, copies are
 * used whatever their age.
 *
 * cesium-native never loads a failed tile again, so a request the network lost (no connection, 5xx, 429) is repeated
 * for a few minutes before it fails.
 *
 * Requests wait on threads of their own: slow servers do not hold up the workers that decode tiles.
 */
class RemoteAssetAccessor final : public CesiumAsync::IAssetAccessor {
public:
	/// diskCache may be null (nothing is kept).
	RemoteAssetAccessor(const std::string& rootUrl, std::shared_ptr<TileDiskCache> diskCache, int64_t checkSeconds);

	/// The tileset is going away: requests that wait for a server give up at once.
	void cancel();

	CesiumAsync::Future<std::shared_ptr<CesiumAsync::IAssetRequest>>
	get(const CesiumAsync::AsyncSystem& asyncSystem,
		const std::string& url,
		const std::vector<THeader>& headers = {}) override;

	CesiumAsync::Future<std::shared_ptr<CesiumAsync::IAssetRequest>> request(
		const CesiumAsync::AsyncSystem& asyncSystem,
		const std::string& verb,
		const std::string& url,
		const std::vector<THeader>& headers = std::vector<THeader>(),
		const std::span<const std::byte>& contentPayload = {}) override;

	void tick() noexcept override {}

	/// http:// or https://
	static bool is_remote_url(const std::string& url);

	/// The URL without a user name and password, for messages and cache keys.
	static std::string without_credentials(const std::string& url);

	struct State;
	const RemoteAssetStats& stats() const;
	/// Bytes the cache's folder holds; 0 without a cache.
	uint64_t cache_size() const;

private:
	std::shared_ptr<State> m_state;
};

#endif // REMOTE_ASSET_ACCESSOR_H
