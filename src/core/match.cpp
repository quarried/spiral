#include "match.hpp"
#include <CoreFoundation/CoreFoundation.h>
#include <algorithm>

namespace spiral {
namespace {
using View = std::string_view;
bool upper(char c) {
    return c >= 'A' && c <= 'Z';
}
bool letter(char c) {
    return c >= 'a' && c <= 'z';
}
bool separator(char c) {
    return static_cast<unsigned char>(c) < 128 && !letter(c) && !upper(c) && !(c >= '0' && c <= '9');
}
// One insertion, deletion, substitution or adjacent transposition at a word start.
bool nearWord(View a, View b) {
    if (a.size() > b.size()) std::swap(a, b);
    if (b.size() - a.size() > 1 || a.empty() || a.front() != b.front()) return false;
    size_t i = 0;
    while (i < a.size() && a[i] == b[i]) ++i;
    if (i == a.size()) return true;
    if (a.size() != b.size()) return a.substr(i) == b.substr(i + 1);
    return a.substr(i + 1) == b.substr(i + 1) ||
           (i + 1 < a.size() && a[i] == b[i + 1] && a[i + 1] == b[i] && a.substr(i + 2) == b.substr(i + 2));
}
struct Candidate {
    std::string text;
    std::vector<size_t> starts;
    void prepare(View name) {
        text.assign(name);
        if (std::any_of(name.begin(), name.end(), [](unsigned char c) { return c >= 128; })) text = foldName(name);
        starts.clear();
        for (size_t i = 0; i < text.size(); ++i) {
            char c = text[i];
            if (!separator(c) && (!i || separator(text[i - 1]) || (upper(c) && letter(text[i - 1]))))
                starts.push_back(i);
        }
        for (char &c : text)
            if (upper(c)) c += 'a' - 'A';
    }
    int score(View word, size_t index) const {
        View name = text;
        if (name == word) return 1200;
        size_t hit = name.find(word);
        if (hit == 0 && name.rfind('.') == word.size()) return 1100;
        int best = hit == 0 ? 880 : hit != View::npos ? 500 : 0;
        for (size_t j = 0; j < starts.size(); ++j) {
            size_t pos = starts[j];
            if (name.substr(pos, word.size()) == word) {
                bool full = pos + word.size() == name.size() || separator(name[pos + word.size()]);
                best = std::max(best, 700 + (full ? 140 : 0) + (j == index ? 130 : 0));
            }
        }
        if (best || word.size() < 2 || word.size() > 100 ||
            word.find_first_not_of("abcdefghijklmnopqrstuvwxyz0123456789") != View::npos)
            return best;
        size_t k = 0;
        for (size_t pos : starts) {
            if (name[pos] == word[k] && ++k == word.size()) return 600;
        }
        if (word.size() < 3) return 0;
        for (size_t pos : starts) {
            if (name[pos] != word.front()) continue;
            size_t end = std::min(name.size(), pos + word.size() * 3);
            k = 1;
            for (size_t i = pos + 1; i < end; ++i) {
                if (name[i] != word[k]) continue;
                if (++k == word.size()) {
                    best = std::max(best, 350 - int(i - pos + 1 - word.size()) * 3);
                    break;
                }
            }
            if (word.size() < 4 || best > 220) continue;
            for (size_t n = word.size() - 1; n <= word.size() + 1 && pos + n <= name.size(); ++n) {
                if (nearWord(word, name.substr(pos, n))) {
                    best = 220;
                    break;
                }
            }
        }
        return best;
    }
};
}

std::string foldName(std::string_view name, bool ignoreAccents) {
    if (std::all_of(name.begin(), name.end(), [](unsigned char c) { return c < 128; })) {
        std::string result(name);
        for (char &c : result)
            if (upper(c)) c += 'a' - 'A';
        return result;
    }
    auto input = CFStringCreateWithBytes(nullptr, reinterpret_cast<const UInt8 *>(name.data()), name.size(),
                                         kCFStringEncodingUTF8, false);
    if (!input) return std::string(name);
    auto folded = CFStringCreateMutableCopy(nullptr, 0, input);
    CFRelease(input);
    if (!folded) return std::string(name);
    CFStringFold(folded,
                 kCFCompareCaseInsensitive |
                     (ignoreAccents ? kCFCompareDiacriticInsensitive | kCFCompareWidthInsensitive : 0),
                 nullptr);
    if (!ignoreAccents) CFStringNormalize(folded, kCFStringNormalizationFormC);
    std::string result(CFStringGetMaximumSizeForEncoding(CFStringGetLength(folded), kCFStringEncodingUTF8) + 1, 0);
    bool ok = CFStringGetCString(folded, result.data(), result.size(), kCFStringEncodingUTF8);
    CFRelease(folded);
    if (!ok || !result.front()) return std::string(name);
    result.resize(std::char_traits<char>::length(result.c_str()));
    return result;
}

int64_t nameScore(const std::vector<std::string> &words, std::string_view name) {
    // The map and listing worker can score different items at the same time.
    thread_local Candidate candidate;
    candidate.prepare(name);
    int64_t score = 0;
    for (size_t i = 0; i < words.size(); ++i) {
        int match = candidate.score(words[i], i);
        if (!match) return 0;
        score += match;
    }
    return score * 128 - int64_t(std::min<size_t>(candidate.text.size(), 100));
}
}
