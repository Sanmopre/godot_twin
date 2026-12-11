#include "process.h"

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <cerrno>
#include <fcntl.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
extern char **environ;
#endif

namespace twin_traffic {

#ifdef _WIN32

namespace {

std::wstring widen(const std::string &s) {
	if (s.empty()) return {};
	const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0);
	std::wstring w(size_t(n), L'\0');
	MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), w.data(), n);
	return w;
}

// Quoting for CommandLineToArgvW / the MSVC runtime.
std::wstring quote(const std::wstring &arg) {
	if (!arg.empty() && arg.find_first_of(L" \t\"") == std::wstring::npos) return arg;
	std::wstring out = L"\"";
	size_t slashes = 0;
	for (wchar_t c : arg) {
		if (c == L'\\') { ++slashes; continue; }
		if (c == L'"') out.append(slashes * 2 + 1, L'\\');
		else out.append(slashes, L'\\');
		slashes = 0;
		out += c;
	}
	out.append(slashes * 2, L'\\');
	out += L'"';
	return out;
}

} // namespace

int run_process(const std::string &exe, const std::vector<std::string> &args, const std::string &log_path,
		std::string &error) {
	std::wstring cmd = quote(widen(exe));
	for (const std::string &a : args) cmd += L" " + quote(widen(a));

	SECURITY_ATTRIBUTES sa{sizeof(sa), nullptr, TRUE};
	HANDLE log = CreateFileW(widen(log_path).c_str(), GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS,
			FILE_ATTRIBUTE_NORMAL, nullptr);
	if (log == INVALID_HANDLE_VALUE) {
		error = "cannot write " + log_path;
		return -1;
	}
	STARTUPINFOW si{};
	si.cb = sizeof(si);
	si.dwFlags = STARTF_USESTDHANDLES;
	si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
	si.hStdOutput = log;
	si.hStdError = log;
	PROCESS_INFORMATION pi{};
	// The program's folder first in the DLL search (its DLLs are next to it).
	std::wstring wexe = widen(exe);
	std::wstring dir = wexe.substr(0, wexe.find_last_of(L"\\/") == std::wstring::npos ? 0 : wexe.find_last_of(L"\\/"));
	const BOOL ok = CreateProcessW(wexe.c_str(), cmd.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr,
			dir.empty() ? nullptr : dir.c_str(), &si, &pi);
	CloseHandle(log);
	if (!ok) {
		error = "cannot start " + exe + " (error " + std::to_string(GetLastError()) + ")";
		return -1;
	}
	WaitForSingleObject(pi.hProcess, INFINITE);
	DWORD code = 1;
	GetExitCodeProcess(pi.hProcess, &code);
	CloseHandle(pi.hProcess);
	CloseHandle(pi.hThread);
	return int(code);
}

#else

int run_process(const std::string &exe, const std::vector<std::string> &args, const std::string &log_path,
		std::string &error) {
	// Exports copy the executable next to the game without its execute bit: restore it
	if (access(exe.c_str(), X_OK) != 0) {
		struct stat st {};
		if (stat(exe.c_str(), &st) == 0) chmod(exe.c_str(), st.st_mode | S_IXUSR | S_IXGRP | S_IXOTH);
		if (access(exe.c_str(), X_OK) != 0) {
			error = "cannot run " + exe + " (missing, or not executable)";
			return -1;
		}
	}
	std::vector<char *> argv;
	argv.push_back(const_cast<char *>(exe.c_str()));
	for (const std::string &a : args) argv.push_back(const_cast<char *>(a.c_str()));
	argv.push_back(nullptr);
	posix_spawn_file_actions_t fa;
	posix_spawn_file_actions_init(&fa);
	posix_spawn_file_actions_addopen(&fa, 1, log_path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
	posix_spawn_file_actions_adddup2(&fa, 1, 2);
	pid_t pid = 0;
	const int rc = posix_spawn(&pid, exe.c_str(), &fa, nullptr, argv.data(), environ);
	posix_spawn_file_actions_destroy(&fa);
	if (rc != 0) {
		error = "cannot start " + exe + " (errno " + std::to_string(rc) + ")";
		return -1;
	}
	int status = 0;
	while (waitpid(pid, &status, 0) < 0) {
		if (errno != EINTR) {
			error = "lost " + exe + " (errno " + std::to_string(errno) + ")";
			return -1;
		}
	}
	return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

#endif

} // namespace twin_traffic
