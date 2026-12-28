#ifndef TILE_DISK_CACHE_H
#define TILE_DISK_CACHE_H

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

/// What a web server answered for one URL, as kept on disk.
struct CachedAsset {
	std::string contentType;
	std::string etag;
	std::string lastModified;
	/// When the server last confirmed this copy (Unix seconds).
	int64_t checkedAt = 0;
	/// When the server last sent a different body than the copy before it (Unix seconds); 0 = never.
	int64_t changedAt = 0;
	std::vector<std::byte> body;
};

/**
 * @brief Downloaded tiles on disk, one file per URL, up to a size limit (the least recently used go first).
 *
 * Every entry carries a checksum and is moved into place once complete, so a run that is killed, or several
 * programs that share the folder, leave no half-written tile that would be read back. Every method may be called
 * from any thread; errors of the disk only mean that nothing is cached.
 */
class TileDiskCache {
public:
	/// The cache of a folder: tilesets that name the same folder share one. The last limit given counts.
	static std::shared_ptr<TileDiskCache> open(const std::string& utf8Directory, uint64_t maximumBytes);

	TileDiskCache(const std::filesystem::path& directory, uint64_t maximumBytes);

	std::optional<CachedAsset> read(const std::string& url);

	void write(const std::string& url, const CachedAsset& asset);

	/// The server confirmed the copy: only its time changes.
	void mark_checked(const std::string& url, int64_t checkedAt);

	/// Bytes in the folder; exact after trim(), counted on from there.
	uint64_t size() const { return m_bytes.load(); }

	/// Measures the folder and deletes the oldest entries if it is over its limit.
	void trim();

private:
	std::filesystem::path path_of(const std::string& url) const;

	std::filesystem::path m_directory;
	std::atomic<uint64_t> m_maximumBytes;
	std::atomic<uint64_t> m_bytes{ 0 };
	std::atomic<bool> m_writeFailed{ false };
	std::mutex m_trimMutex;
};

#endif // TILE_DISK_CACHE_H
