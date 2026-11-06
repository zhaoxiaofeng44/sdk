#include <cstdio>
#include <exception>
#include <stdexcept>
#include <string>
#include <vector>

int main(int argc, char**) {
    std::vector<std::string> steps;
    try {
        steps.push_back("outer-try");
        try {
            steps.push_back("inner-try");
            throw std::runtime_error("inner");
        } catch (const std::runtime_error& e) {
            steps.push_back(std::string("inner-catch: ") + e.what());
            if (argc > 1) throw std::runtime_error("rethrown");
        }
    } catch (const std::runtime_error& e) {
        steps.push_back(std::string("outer-catch: ") + e.what());
    }
    std::vector<std::string> expected{"outer-try", "inner-try", "inner-catch: inner"};
    if (argc > 1) expected.push_back("outer-catch: rethrown");
    for (const auto& step : steps) std::puts(step.c_str());
    if (steps != expected) return 1;
    std::exception_ptr saved;
    try {
        throw std::runtime_error("saved");
    } catch (...) {
        saved = std::current_exception();
    }
    try {
        std::rethrow_exception(saved);
    } catch (const std::runtime_error& e) {
        return std::string(e.what()) == "saved" ? 0 : 1;
    }
    return 1;
}
