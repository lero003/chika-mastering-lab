// Local test harness for engine/SideClarity.hpp.  It is not part of the app.
#include "../engine/SideClarity.hpp"

#include <cstring>
#include <cstdlib>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

using namespace chika;

static std::vector<char> readBytes(const std::string& path) {
    std::ifstream input(path, std::ios::binary);
    if (!input) throw std::runtime_error("cannot read " + path);
    input.seekg(0, std::ios::end);
    const std::streamoff length = input.tellg();
    input.seekg(0, std::ios::beg);
    std::vector<char> bytes(static_cast<size_t>(length));
    if (length > 0) input.read(bytes.data(), static_cast<std::streamsize>(length));
    return bytes;
}

static void writeBytes(const std::string& path, const Audio& audio) {
    std::ofstream output(path, std::ios::binary);
    if (!output) throw std::runtime_error("cannot write " + path);
    output.write(reinterpret_cast<const char*>(audio.data()),
                 std::streamsize(audio.size() * sizeof(float)));
}

static void writeReport(const std::string& path, const sideClarity::Report& report) {
    std::ofstream out(path);
    if (!out) throw std::runtime_error("cannot write " + path);
    out << std::setprecision(17);
    out << "{";
    out << "\"applied\":" << (report.applied ? "true" : "false")
        << ",\"reason\":\"" << report.reason << "\""
        << ",\"fullBlocks\":" << report.fullBlocks
        << ",\"eligibleBlocks\":" << report.eligibleBlocks
        << ",\"appliedBlocks\":" << report.appliedBlocks
        << ",\"appliedSeconds\":" << report.appliedSeconds
        << ",\"influenceSeconds\":" << report.influenceSeconds
        << ",\"changedSeconds\":" << report.changedSeconds
        << ",\"changedStartSeconds\":" << report.changedStartSeconds
        << ",\"changedEndSeconds\":" << report.changedEndSeconds
        << ",\"maxWeight\":" << report.maxWeight
        << ",\"observedMaxReductionDb\":" << report.observedMaxReductionDb
        << ",\"maxMidDelta\":" << report.maxMidDelta
        << ",\"protectionIntervals\":" << report.protectionIntervals
        << ",\"protectedSeconds\":" << report.protectedSeconds
        << ",\"blocks\":[";
    for (size_t i = 0; i < report.blocks.size(); ++i) {
        const auto& block = report.blocks[i];
        if (i) out << ",";
        out << "{\"index\":" << block.index
            << ",\"eligible\":" << (block.eligible ? "true" : "false")
            << ",\"applied\":" << (block.applied ? "true" : "false")
            << ",\"mask\":" << block.targetMask
            << ",\"hits\":[" << block.hits[0] << "," << block.hits[1] << ","
            << block.hits[2] << "," << block.hits[3] << "]"
            << ",\"active\":[" << block.active[0] << "," << block.active[1] << ","
            << block.active[2] << "," << block.active[3] << "]"
            << ",\"dense\":[" << (block.dense[0] ? "true" : "false") << ","
            << (block.dense[1] ? "true" : "false") << ","
            << (block.dense[2] ? "true" : "false") << ","
            << (block.dense[3] ? "true" : "false") << "]}";
    }
    out << "],\"ranges\":[";
    for (size_t i = 0; i < report.ranges.size(); ++i) {
        const auto& range = report.ranges[i];
        if (i) out << ",";
        out << "{\"firstBlock\":" << range.firstBlock
            << ",\"lastBlock\":" << range.lastBlock
            << ",\"coreStartSeconds\":" << range.coreStartSeconds
            << ",\"coreEndSeconds\":" << range.coreEndSeconds
            << ",\"influenceStartSeconds\":" << range.influenceStartSeconds
            << ",\"influenceEndSeconds\":" << range.influenceEndSeconds
            << ",\"target48\":" << (range.target48 ? "true" : "false")
            << ",\"target812\":" << (range.target812 ? "true" : "false") << "}";
    }
    out << "]}\n";
}

int main(int argc, char** argv) {
    if (argc != 4) {
        std::cerr << "usage: side_clarity_harness <input.f32> <output.f32> <report.json>\n";
        return 2;
    }
    try {
        const std::vector<char> bytes = readBytes(argv[1]);
        if (bytes.empty() || bytes.size() % (2 * sizeof(float)) != 0) {
            throw std::runtime_error("input must be interleaved stereo float32");
        }
        Audio audio(bytes.size() / sizeof(float));
        std::memcpy(audio.data(), bytes.data(), bytes.size());
        sideClarity::Options options;
        options.enabled = true;
        const sideClarity::Report report = sideClarity::process(audio, options);
        writeBytes(argv[2], audio);
        writeReport(argv[3], report);
        std::cout << "processed " << audio.size() / 2 << " frames; "
                  << (report.applied ? "applied" : "skipped")
                  << " (" << report.reason << ")\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "harness failed: " << error.what() << "\n";
        return 1;
    }
}
