// curl's headers include windows.h
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <curl/curl.h>

#include "RemoteAssetAccessor.h"

#include "../Models/ThreadPoolTaskProcessor.h"

#include <CesiumAsync/AsyncSystem.h>
#include <CesiumAsync/IAssetRequest.h>
#include <CesiumAsync/IAssetResponse.h>
#include <CesiumAsync/Promise.h>

#include <spdlog/spdlog.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <optional>
#include <thread>

using CesiumAsync::HttpHeaders;
using CesiumAsync::IAssetRequest;
using CesiumAsync::IAssetResponse;

struct RemoteAssetAccessor::State {
	std::string rootUrl;
	std::shared_ptr<TileDiskCache> diskCache;
	int64_t checkSeconds = 0;
	RemoteAssetStats stats;
	std::atomic<bool> cancelled{ false };
	/// Copies the server confirmed before this time are checked again: the tileset changed then.
	std::atomic<int64_t> tilesetChangedAt{ 0 };
	/// Until then (steady clock, ms) the server counts as unreachable for tiles that are on disk.
	std::atomic<int64_t> offlineUntil{ 0 };
	/// When the server was lost (steady clock, ms). An answer to an older request says nothing about now.
	std::atomic<int64_t> lostAt{ 0 };
};

namespace {

using Clock = std::chrono::steady_clock;

/// As many as cesium-native loads tiles at a time (maximum_simultaneous_tile_loads, 20 by default).
constexpr unsigned NETWORK_THREADS = 20;
constexpr unsigned DISK_THREADS = 4;
constexpr long CONNECT_TIMEOUT_SECONDS = 10;
/// A transfer slower than this many bytes per second for this long counts as lost.
constexpr long STALLED_BYTES_PER_SECOND = 100;
constexpr long STALLED_SECONDS = 20;
constexpr auto GIVE_UP_AFTER = std::chrono::minutes(5);
constexpr auto LONGEST_PAUSE = std::chrono::seconds(15);
constexpr int64_t OFFLINE_MILLISECONDS = 15000;

int64_t steady_ms() {
	return std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now().time_since_epoch()).count();
}

/// Never destroyed, like ThreadPoolTaskProcessor::shared().
ThreadPoolTaskProcessor& network_pool() {
	static auto* pool = new ThreadPoolTaskProcessor(NETWORK_THREADS);
	return *pool;
}

ThreadPoolTaskProcessor& disk_pool() {
	static auto* pool = new ThreadPoolTaskProcessor(DISK_THREADS);
	return *pool;
}

class RemoteResponse final : public IAssetResponse {
public:
	uint16_t status = 0;
	std::string type;
	HttpHeaders fields;
	std::vector<std::byte> body;

	uint16_t statusCode() const override { return status; }
	std::string contentType() const override { return type; }
	const HttpHeaders& headers() const override { return fields; }
	std::span<const std::byte> data() const override { return body; }

	std::string field(const char* name) const {
		const auto it = fields.find(name);
		return it == fields.end() ? std::string() : it->second;
	}
};

class RemoteRequest final : public IAssetRequest {
public:
	RemoteRequest(std::string url, const std::vector<CesiumAsync::IAssetAccessor::THeader>& headers, RemoteResponse&& response) :
			m_url(std::move(url)), m_headers(headers.begin(), headers.end()), m_response(std::move(response)) {}

	const std::string& method() const override { return m_method; }
	const std::string& url() const override { return m_url; }
	const HttpHeaders& headers() const override { return m_headers; }
	const IAssetResponse* response() const override { return &m_response; }

private:
	std::string m_method = "GET";
	std::string m_url;
	HttpHeaders m_headers;
	RemoteResponse m_response;
};

size_t on_body(char* data, size_t size, size_t count, void* user) {
	auto& body = static_cast<RemoteResponse*>(user)->body;
	const auto* bytes = reinterpret_cast<const std::byte*>(data);
	body.insert(body.end(), bytes, bytes + size * count);
	return size * count;
}

size_t on_header(char* data, size_t size, size_t count, void* user) {
	auto& response = *static_cast<RemoteResponse*>(user);
	const std::string line(data, size * count);
	if (line.rfind("HTTP/", 0) == 0) {
		response.fields.clear(); // a redirect's answer came before this one
		return line.size();
	}
	const size_t colon = line.find(':');
	if (colon != std::string::npos) {
		const size_t start = line.find_first_not_of(" \t", colon + 1);
		const size_t end = line.find_last_not_of(" \t\r\n");
		response.fields[line.substr(0, colon)] =
				start == std::string::npos || end < start ? std::string() : line.substr(start, end - start + 1);
	}
	return line.size();
}

/// Lets a waiting transfer go when its tileset is gone.
int on_progress(void* user, curl_off_t, curl_off_t, curl_off_t, curl_off_t) {
	return static_cast<const std::atomic<bool>*>(user)->load() ? 1 : 0;
}

/// The system's certificates. Windows and macOS builds of curl find them; the static OpenSSL of a Linux build only
/// knows the folder of the machine it was built on.
const std::string& certificate_file() {
	static const std::string file = [] {
#if defined(__linux__)
		if (const char* own = std::getenv("SSL_CERT_FILE")) {
			return std::string(own);
		}
		for (const char* path : { "/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt",
					 "/etc/ssl/ca-bundle.pem", "/etc/ssl/cert.pem" }) {
			std::error_code error;
			if (std::filesystem::exists(path, error)) {
				return std::string(path);
			}
		}
#endif
		return std::string();
	}();
	return file;
}

/// Errors that asking again does not cure.
bool is_final(CURLcode code) {
	return code == CURLE_PEER_FAILED_VERIFICATION || code == CURLE_SSL_CACERT_BADFILE || code == CURLE_URL_MALFORMAT ||
			code == CURLE_UNSUPPORTED_PROTOCOL || code == CURLE_TOO_MANY_REDIRECTS;
}

/// One request. An empty result: the server could not be reached, or the answer broke off; error says why, and
/// hopeless that asking again does not help.
std::optional<RemoteResponse> fetch(
		const std::string& url,
		const std::vector<CesiumAsync::IAssetAccessor::THeader>& headers,
		RemoteAssetAccessor::State& state,
		std::string& error,
		bool& hopeless) {
	static const CURLcode initialised = curl_global_init(CURL_GLOBAL_ALL);
	(void)initialised;
	// One handle per thread, never cleaned up: it keeps its connection open for the next tile
	thread_local CURL* curl = curl_easy_init();
	if (curl == nullptr) {
		error = "curl does not start";
		return std::nullopt;
	}
	curl_easy_reset(curl);
	RemoteResponse response;
	char message[CURL_ERROR_SIZE] = "";
	curl_slist* list = nullptr;
	for (const auto& [name, value] : headers) {
		list = curl_slist_append(list, (name + ": " + value).c_str());
	}
	curl_easy_setopt(curl, CURLOPT_URL, url.c_str());
	curl_easy_setopt(curl, CURLOPT_HTTPHEADER, list);
	curl_easy_setopt(curl, CURLOPT_USERAGENT, "GodotDigitalTwin");
	curl_easy_setopt(curl, CURLOPT_PROTOCOLS_STR, "http,https");
	curl_easy_setopt(curl, CURLOPT_REDIR_PROTOCOLS_STR, "http,https");
	curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 1L);
	curl_easy_setopt(curl, CURLOPT_MAXREDIRS, 5L);
	curl_easy_setopt(curl, CURLOPT_ACCEPT_ENCODING, ""); // every encoding this curl can undo
	curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
	curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, CONNECT_TIMEOUT_SECONDS);
	curl_easy_setopt(curl, CURLOPT_LOW_SPEED_LIMIT, STALLED_BYTES_PER_SECOND);
	curl_easy_setopt(curl, CURLOPT_LOW_SPEED_TIME, STALLED_SECONDS);
	curl_easy_setopt(curl, CURLOPT_ERRORBUFFER, message);
	curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, on_body);
	curl_easy_setopt(curl, CURLOPT_WRITEDATA, &response);
	curl_easy_setopt(curl, CURLOPT_HEADERFUNCTION, on_header);
	curl_easy_setopt(curl, CURLOPT_HEADERDATA, &response);
	curl_easy_setopt(curl, CURLOPT_NOPROGRESS, 0L);
	curl_easy_setopt(curl, CURLOPT_XFERINFOFUNCTION, on_progress);
	curl_easy_setopt(curl, CURLOPT_XFERINFODATA, &state.cancelled);
	if (!certificate_file().empty()) {
		curl_easy_setopt(curl, CURLOPT_CAINFO, certificate_file().c_str());
	}

	const CURLcode code = curl_easy_perform(curl);
	curl_slist_free_all(list);
	state.stats.requests++;
	curl_off_t received = 0;
	curl_easy_getinfo(curl, CURLINFO_SIZE_DOWNLOAD_T, &received);
	state.stats.downloadedBytes += static_cast<uint64_t>(received);
	if (code != CURLE_OK) {
		error = message[0] != '\0' ? message : curl_easy_strerror(code);
		hopeless = is_final(code);
		return std::nullopt;
	}
	long status = 0;
	curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status);
	response.status = static_cast<uint16_t>(status);
	response.type = response.field("Content-Type");
	return response;
}

/// The server is there but cannot answer now.
bool is_temporary(uint16_t status) {
	return status == 408 || status == 429 || status >= 500;
}

RemoteResponse from_copy(CachedAsset&& copy) {
	RemoteResponse response;
	response.status = 200;
	response.type = std::move(copy.contentType);
	response.fields["Content-Type"] = response.type;
	response.body = std::move(copy.body);
	return response;
}

/// Asks the server, with the copy on disk (if any) as the fallback.
RemoteResponse ask_server(
		RemoteAssetAccessor::State& state,
		const std::string& url,
		const std::string& key,
		const std::vector<CesiumAsync::IAssetAccessor::THeader>& headers,
		std::optional<CachedAsset>&& copy) {
	RemoteAssetStats& stats = state.stats;
	const bool isRoot = key == state.rootUrl;
	std::vector<CesiumAsync::IAssetAccessor::THeader> asked = headers;
	if (copy) {
		if (!copy->etag.empty()) {
			asked.emplace_back("If-None-Match", copy->etag);
		} else if (!copy->lastModified.empty()) {
			asked.emplace_back("If-Modified-Since", copy->lastModified);
		}
	}

	if (state.cancelled) {
		RemoteResponse none;
		none.status = 503;
		return none;
	}
	const Clock::time_point start = Clock::now();
	std::chrono::milliseconds pause(500);
	std::optional<RemoteResponse> answer;
	std::string error;
	bool hopeless = false;
	int64_t askedAt = 0;
	while (true) {
		askedAt = steady_ms();
		answer = fetch(url, asked, state, error, hopeless);
		if (answer && !is_temporary(answer->status)) {
			break;
		}
		if (state.cancelled) {
			break;
		}
		if (answer) {
			error = "HTTP " + std::to_string(answer->status);
		}
		if (stats.serverReachable.exchange(false)) {
			state.lostAt = steady_ms();
			spdlog::default_logger()->warn("[3D Tiles] {}: {}. {}", key, error,
					copy ? "Using the tiles on disk." : hopeless ? "Not trying again." : "Trying again for up to five minutes.");
		}
		if (copy) {
			state.offlineUntil = steady_ms() + OFFLINE_MILLISECONDS;
			stats.usedOffline++;
			if (isRoot) {
				state.tilesetChangedAt = copy->changedAt;
			}
			return from_copy(std::move(*copy));
		}
		if (hopeless || Clock::now() - start > GIVE_UP_AFTER) {
			break;
		}
		stats.retries++;
		const Clock::time_point until = Clock::now() + pause;
		while (Clock::now() < until && !state.cancelled) {
			std::this_thread::sleep_for(std::chrono::milliseconds(50));
		}
		pause = std::min<std::chrono::milliseconds>(pause * 2, LONGEST_PAUSE);
	}

	if (!answer || is_temporary(answer->status)) {
		stats.failures++;
		if (!state.cancelled) {
			spdlog::default_logger()->error("[3D Tiles] Gave up on {}: {}", key, error);
		}
		RemoteResponse failed;
		failed.status = answer ? answer->status : 503;
		return failed;
	}
	if (!stats.serverReachable && askedAt > state.lostAt && !stats.serverReachable.exchange(true)) {
		state.offlineUntil = 0;
		spdlog::default_logger()->warn("[3D Tiles] The tile server answers again.");
	}

	const int64_t now = static_cast<int64_t>(std::time(nullptr));
	if (answer->status == 304 && copy) {
		stats.confirmed++;
		state.diskCache->mark_checked(key, now);
		if (isRoot) {
			state.tilesetChangedAt = copy->changedAt;
		}
		return from_copy(std::move(*copy));
	}
	if (answer->status < 200 || answer->status >= 300) {
		// Refused or not there: cesium-native reports it with the tile. The copy is not used, the server says no.
		stats.failures++;
		return std::move(*answer);
	}
	CachedAsset fresh;
	fresh.checkedAt = now;
	if (copy) {
		// A server without ETag and Last-Modified sends the same body every time
		const bool canTell = !copy->etag.empty() || !copy->lastModified.empty();
		fresh.changedAt = canTell || copy->body != answer->body ? now : copy->changedAt;
	}
	if (isRoot) {
		state.tilesetChangedAt = fresh.changedAt;
	}
	if (state.diskCache != nullptr && answer->status == 200 &&
			answer->field("Cache-Control").find("no-store") == std::string::npos) {
		fresh.contentType = answer->type;
		fresh.etag = answer->field("ETag");
		fresh.lastModified = answer->field("Last-Modified");
		fresh.body = answer->body;
		state.diskCache->write(key, fresh);
	}
	return std::move(*answer);
}

} // namespace

RemoteAssetAccessor::RemoteAssetAccessor(
		const std::string& rootUrl, std::shared_ptr<TileDiskCache> diskCache, int64_t checkSeconds) :
		m_state(std::make_shared<State>()) {
	m_state->rootUrl = without_credentials(rootUrl);
	m_state->diskCache = std::move(diskCache);
	m_state->checkSeconds = checkSeconds;
	if (m_state->diskCache != nullptr) {
		disk_pool().startTask([cache = m_state->diskCache] { cache->trim(); });
	}
}

void RemoteAssetAccessor::cancel() {
	m_state->cancelled = true;
}

CesiumAsync::Future<std::shared_ptr<IAssetRequest>> RemoteAssetAccessor::get(
		const CesiumAsync::AsyncSystem& asyncSystem,
		const std::string& url,
		const std::vector<THeader>& headers) {
	auto promise = asyncSystem.createPromise<std::shared_ptr<IAssetRequest>>();
	auto future = promise.getFuture();
	if (!is_remote_url(url)) {
		// A tileset from the web has no business with the files of this computer
		spdlog::default_logger()->error("[3D Tiles] A tileset from the web asks for {}: not loaded", url);
		RemoteResponse refused;
		refused.status = 403;
		promise.resolve(std::make_shared<RemoteRequest>(url, headers, std::move(refused)));
		return future;
	}

	m_state->stats.pending++;
	auto answer = [state = m_state, url, headers, promise](RemoteResponse&& response) {
		promise.resolve(std::make_shared<RemoteRequest>(url, headers, std::move(response)));
		state->stats.pending--;
	};
	auto ask = [state = m_state, url, headers, answer](std::optional<CachedAsset>&& copy) {
		answer(ask_server(*state, url, without_credentials(url), headers, std::move(copy)));
	};
	if (m_state->diskCache == nullptr) {
		network_pool().startTask([ask] { ask(std::nullopt); });
		return future;
	}
	disk_pool().startTask([state = m_state, url, answer, ask] {
		const std::string key = without_credentials(url);
		std::optional<CachedAsset> copy = state->diskCache->read(key);
		if (copy && key != state->rootUrl) {
			const int64_t age = static_cast<int64_t>(std::time(nullptr)) - copy->checkedAt;
			const bool fresh = age >= 0 && age < state->checkSeconds && copy->checkedAt >= state->tilesetChangedAt;
			const bool offline = steady_ms() < state->offlineUntil;
			if (fresh || offline) {
				(fresh ? state->stats.cacheHits : state->stats.usedOffline)++;
				answer(from_copy(std::move(*copy)));
				return;
			}
		}
		network_pool().startTask([ask, copy = std::move(copy)]() mutable { ask(std::move(copy)); });
	});
	return future;
}

CesiumAsync::Future<std::shared_ptr<IAssetRequest>> RemoteAssetAccessor::request(
		const CesiumAsync::AsyncSystem& asyncSystem,
		const std::string& verb,
		const std::string& url,
		const std::vector<THeader>& headers,
		const std::span<const std::byte>& contentPayload) {
	if (verb == "GET") {
		return this->get(asyncSystem, url, headers);
	}
	RemoteResponse refused;
	refused.status = 405;
	return asyncSystem.createResolvedFuture<std::shared_ptr<IAssetRequest>>(
			std::make_shared<RemoteRequest>(url, headers, std::move(refused)));
}

bool RemoteAssetAccessor::is_remote_url(const std::string& url) {
	std::string scheme = url.substr(0, std::min<size_t>(url.size(), 8));
	std::transform(scheme.begin(), scheme.end(), scheme.begin(), [](unsigned char c) { return std::tolower(c); });
	return scheme.rfind("http://", 0) == 0 || scheme == "https://";
}

std::string RemoteAssetAccessor::without_credentials(const std::string& url) {
	const size_t scheme = url.find("://");
	if (scheme == std::string::npos) {
		return url;
	}
	const size_t host = scheme + 3;
	const size_t at = url.substr(0, url.find_first_of("/?#", host)).rfind('@');
	return at == std::string::npos || at < host ? url : url.substr(0, host) + url.substr(at + 1);
}

const RemoteAssetStats& RemoteAssetAccessor::stats() const {
	return m_state->stats;
}

uint64_t RemoteAssetAccessor::cache_size() const {
	return m_state->diskCache != nullptr ? m_state->diskCache->size() : 0;
}
