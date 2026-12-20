#pragma once
#include <string>
#include <string_view>
#include <vector>

namespace spiral {
std::string foldName(std::string_view name, bool ignoreAccents = true);
int64_t nameScore(const std::vector<std::string> &words, std::string_view name);
}
