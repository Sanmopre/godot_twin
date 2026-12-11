// Runs an external program (netconvert) and waits for it, with its output in a log file. No shell involved.
#pragma once

#include <string>
#include <vector>

namespace twin_traffic {

// Returns the exit code, or -1 if the program could not be started (`error` says why).
int run_process(const std::string &exe, const std::vector<std::string> &args, const std::string &log_path,
		std::string &error);

} // namespace twin_traffic
