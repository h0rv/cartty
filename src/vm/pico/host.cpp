#include <filesystem>
#include <fstream>
#include <iterator>
#include "host.h"

Host::Host(int, int) {}
InputState_t Host::scanInput() {
    auto input = latched;
    latched.KDown = 0;
    return input;
}
std::string Host::getCartDataFile(std::string key) {
    return (std::filesystem::path(dataDir) / (key + ".p8d.txt")).string();
}
std::string Host::getCartDataFileContents(std::string key) {
    std::ifstream file(getCartDataFile(key), std::ios::binary);
    char bytes[521]; // 64 words of 8 hex digits, plus 8 newlines
    file.read(bytes, sizeof bytes);
    return file.gcount() <= 520 ? std::string(bytes, file.gcount()) : "";
}
void Host::saveCartData(std::string key, std::string value) {
    std::ofstream file(getCartDataFile(key), std::ios::binary);
    file << value;
}
std::string Host::getCartDirectory() { return _cartDirectory; }
void Host::setCartDirectory(std::string dir) { _cartDirectory = dir; }
std::string Host::customBiosLua() { return {}; }
std::vector<std::string> Host::listdirs() { return {}; }
std::vector<std::string> Host::listcarts() { return {}; }
int Host::getSetting(std::string) { return 0; }
void Host::setSetting(std::string, int) {}
void Host::unpackCarts() {}
// The bridge owns timing, video and audio. Never enter upstream's GameLoop.
bool Host::shouldRunMainLoop() { return false; }
bool Host::shouldQuit() { return false; }
void Host::waitForTargetFps() {}
void Host::changeStretch() {}
void Host::drawFrame(uint8_t*, uint8_t*, uint8_t) {}
bool Host::shouldFillAudioBuff() { return false; }
void* Host::getAudioBufferPointer() { return nullptr; }
size_t Host::getAudioBufferSize() { return 0; }
void Host::playFilledAudioBuffer() {}
