#include "TileDiskCache.h"

#include <spdlog/spdlog.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <fstream>
#include <map>
#include <random>
#include <type_traits>

namespace fs = std::filesystem;

namespace {

constexpr char MAGIC[8] = { 'G', 'D', 'T', 'T', 'I', 'L', 'E', '1' };
constexpr const char* ENTRY_EXTENSION = ".tile";
constexpr const char* PARTIAL_EXTENSION = ".part";

/// Start of an entry's file (little endian, as every platform this runs on); then the texts (url, content type,
/// etag, last modified, each ended by '\n') and the body.
struct EntryHeader {
	char magic[8];
	int64_t checkedAt;
	int64_t changedAt;
	uint64_t bodySize;
	uint64_t bodyHash;
	uint64_t textSize;
};
static_assert(sizeof(EntryHeader) == 48 && std::is_trivially_copyable_v<EntryHeader>);

uint64_t fnv1a(const void* data, size_t size, uint64_t hash = 14695981039346656037ull) {
	const auto* bytes = static_cast<const unsigned char*>(data);
	for (size_t i = 0; i < size; ++i) {
		hash = (hash ^ bytes[i]) * 1099511628211ull;
	}
	return hash;
}

/// A header value on one line.
std::string one_line(std::string text) {
	std::replace(text.begin(), text.end(), '\n', ' ');
	return text;
}

std::string random_suffix() {
	thread_local std::mt19937_64 generator{ std::random_device{}() };
	char text[17];
	std::snprintf(text, sizeof(text), "%016llx", static_cast<unsigned long long>(generator()));
	return text;
}

} // namespace

std::shared_ptr<TileDiskCache> TileDiskCache::open(const std::string& utf8Directory, uint64_t maximumBytes) {
	static std::mutex mutex;
	static auto* caches = new std::map<std::string, std::shared_ptr<TileDiskCache>>();
	std::lock_guard<std::mutex> lock(mutex);
	std::shared_ptr<TileDiskCache>& cache = (*caches)[utf8Directory];
	if (cache == nullptr) {
		cache = std::make_shared<TileDiskCache>(
			fs::path(std::u8string(utf8Directory.begin(), utf8Directory.end())), maximumBytes);
	}
	cache->m_maximumBytes = maximumBytes;
	return cache;
}

TileDiskCache::TileDiskCache(const fs::path& directory, uint64_t maximumBytes) :
		m_directory(directory), m_maximumBytes(maximumBytes) {}

fs::path TileDiskCache::path_of(const std::string& url) const {
	char name[17];
	std::snprintf(name, sizeof(name), "%016llx", static_cast<unsigned long long>(fnv1a(url.data(), url.size())));
	// 256 folders: some file systems slow down with hundreds of thousands of files in one
	return m_directory / std::string(name, 2) / (std::string(name) + ENTRY_EXTENSION);
}

std::optional<CachedAsset> TileDiskCache::read(const std::string& url) {
	const fs::path path = this->path_of(url);
	std::ifstream file(path, std::ios::binary);
	EntryHeader header;
	if (!file.read(reinterpret_cast<char*>(&header), sizeof(header)) ||
			std::memcmp(header.magic, MAGIC, sizeof(MAGIC)) != 0) {
		return std::nullopt;
	}
	std::error_code error;
	const uint64_t fileSize = fs::file_size(path, error);
	if (error || header.textSize > fileSize || header.bodySize > fileSize ||
			sizeof(header) + header.textSize + header.bodySize != fileSize) {
		return std::nullopt;
	}
	std::string text(header.textSize, '\0');
	CachedAsset asset;
	asset.body.resize(header.bodySize);
	file.read(text.data(), static_cast<std::streamsize>(text.size()));
	file.read(reinterpret_cast<char*>(asset.body.data()), static_cast<std::streamsize>(asset.body.size()));
	if (!file || fnv1a(asset.body.data(), asset.body.size()) != header.bodyHash) {
		return std::nullopt;
	}
	std::string storedUrl;
	size_t start = 0;
	for (std::string* field : { &storedUrl, &asset.contentType, &asset.etag, &asset.lastModified }) {
		const size_t end = text.find('\n', start);
		if (end == std::string::npos) {
			return std::nullopt;
		}
		*field = text.substr(start, end - start);
		start = end + 1;
	}
	if (storedUrl != url) {
		return std::nullopt; // another URL with the same hash
	}
	asset.checkedAt = header.checkedAt;
	asset.changedAt = header.changedAt;

	// Last use, for trim(): the file's time, written at most once an hour
	const auto now = fs::file_time_type::clock::now();
	const auto used = fs::last_write_time(path, error);
	if (!error && now - used > std::chrono::hours(1)) {
		fs::last_write_time(path, now, error);
	}
	return asset;
}

void TileDiskCache::write(const std::string& url, const CachedAsset& asset) {
	const fs::path path = this->path_of(url);
	const std::string text = url + '\n' + one_line(asset.contentType) + '\n' + one_line(asset.etag) + '\n' +
			one_line(asset.lastModified) + '\n';
	EntryHeader header;
	std::memcpy(header.magic, MAGIC, sizeof(MAGIC));
	header.checkedAt = asset.checkedAt;
	header.changedAt = asset.changedAt;
	header.bodySize = asset.body.size();
	header.bodyHash = fnv1a(asset.body.data(), asset.body.size());
	header.textSize = text.size();

	std::error_code error;
	fs::create_directories(path.parent_path(), error);
	fs::path partial = path;
	partial += "." + random_suffix() + PARTIAL_EXTENSION;
	bool written = false;
	{
		std::ofstream file(partial, std::ios::binary | std::ios::trunc);
		file.write(reinterpret_cast<const char*>(&header), sizeof(header));
		file.write(text.data(), static_cast<std::streamsize>(text.size()));
		file.write(reinterpret_cast<const char*>(asset.body.data()), static_cast<std::streamsize>(asset.body.size()));
		file.close();
		written = !file.fail();
	}
	const uint64_t newSize = sizeof(header) + text.size() + asset.body.size();
	uint64_t oldSize = fs::file_size(path, error);
	if (error) {
		oldSize = 0;
	}
	if (written) {
		fs::rename(partial, path, error);
		if (error) {
			fs::remove(partial, error);
			return; // Windows: another thread is reading the old copy; it is written at the next check
		}
	} else {
		fs::remove(partial, error);
		if (!m_writeFailed.exchange(true)) {
			spdlog::default_logger()->warn("[3D Tiles] Cannot write to the tile cache: is the disk full, or the folder read-only?");
		}
		return;
	}
	m_bytes += newSize;
	m_bytes -= std::min<uint64_t>(oldSize, m_bytes.load());
	if (m_bytes.load() > m_maximumBytes.load()) {
		this->trim();
	}
}

void TileDiskCache::mark_checked(const std::string& url, int64_t checkedAt) {
	std::fstream file(this->path_of(url), std::ios::binary | std::ios::in | std::ios::out);
	if (file) {
		file.seekp(offsetof(EntryHeader, checkedAt));
		file.write(reinterpret_cast<const char*>(&checkedAt), sizeof(checkedAt));
	}
}

void TileDiskCache::trim() {
	std::unique_lock<std::mutex> lock(m_trimMutex, std::try_to_lock);
	if (!lock.owns_lock()) {
		return; // another thread is at it
	}
	struct Entry {
		fs::path path;
		fs::file_time_type used;
		uint64_t size;
	};
	std::vector<Entry> entries;
	uint64_t total = 0;
	std::error_code error;
	const auto now = fs::file_time_type::clock::now();
	// Only this cache's own files (<2 digits>/<hash>.tile and what a killed run left of them) are ever deleted:
	// the folder is the user's to choose and may hold other things.
	for (fs::directory_iterator folder(m_directory, error), end; !error && folder != end; folder.increment(error)) {
		std::error_code skip;
		if (folder->path().filename().native().size() != 2 || !folder->is_directory(skip)) {
			continue;
		}
		for (fs::directory_iterator file(folder->path(), skip); !skip && file != end; file.increment(skip)) {
			std::error_code gone;
			const fs::path extension = file->path().extension();
			const auto used = file->last_write_time(gone);
			const uint64_t size = gone ? 0 : file->file_size(gone);
			if (gone) {
				continue;
			}
			if (extension == PARTIAL_EXTENSION) {
				if (now - used > std::chrono::hours(1)) {
					fs::remove(file->path(), gone);
				}
			} else if (extension == ENTRY_EXTENSION) {
				entries.push_back({ file->path(), used, size });
				total += size;
			}
		}
	}
	const uint64_t maximum = m_maximumBytes.load();
	if (total > maximum) {
		std::sort(entries.begin(), entries.end(), [](const Entry& a, const Entry& b) { return a.used < b.used; });
		// Down to 90 %, so that the next tiles do not start this again
		const uint64_t target = maximum - maximum / 10;
		for (const Entry& entry : entries) {
			if (total <= target) {
				break;
			}
			if (fs::remove(entry.path, error)) {
				total -= entry.size;
			}
		}
	}
	m_bytes = total;
}
