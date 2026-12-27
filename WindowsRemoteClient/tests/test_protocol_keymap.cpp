#include <cassert>
#include <cmath>
#include <filesystem>
#include <iostream>
#include <string>
#include <vector>

#include "Config.h"
#include "Keymap.h"
#include "Protocol.h"

using namespace dh;

static void testHandshakeAndClipboardFormat() {
    auto info = protocol::makeComputerInfoMessage("Jason's \"PC\"\\1", "Windows", 59621);
    assert(info == "computerInfo:{\"name\":\"Jason's \\\"PC\\\"\\\\1\",\"os\":\"Windows\",\"udpPort\":59621,\"edgeReturn\":true,\"fileTransfer\":2}\n");

    auto clip = protocol::parseLine("clipboard:Hello DynamicHelper 世界\r\n");
    assert(clip.has_value());
    assert(clip->kind == RemoteInputMessage::Kind::ClipboardSync);
    assert(clip->clipboardText == "Hello DynamicHelper 世界");

    auto rel = protocol::parseLine("release:\n");
    assert(rel.has_value());
    assert(rel->kind == RemoteInputMessage::Kind::ReleaseAll);

    auto ret = protocol::makeEdgeReturnMessage(ScreenEdge::Left, 0.425);
    assert(ret == "edgeReturn:{\"edge\":\"left\",\"pos\":0.4250}\n");

    auto enter = protocol::parseLine("enter:{\"edge\":\"left\",\"pos\":0.35,\"minPos\":0.1,\"maxPos\":0.9}\n");
    assert(enter.has_value());
    assert(enter->kind == RemoteInputMessage::Kind::EdgeEnter);
    assert(enter->edge == ScreenEdge::Left);
    assert(enter->returnEdge == ScreenEdge::Left);
    assert(std::abs(enter->edgePosition - 0.35) < 1e-6);
    assert(std::abs(enter->edgeMinPos - 0.1) < 1e-6);
    assert(std::abs(enter->edgeMaxPos - 0.9) < 1e-6);

    auto boundary = protocol::parseLine("boundary:{\"enabled\":true,\"returnEdge\":\"right\",\"minPos\":0.2,\"maxPos\":0.8}\n");
    assert(boundary.has_value());
    assert(boundary->kind == RemoteInputMessage::Kind::BoundaryConfig);
    assert(boundary->boundaryEnabled == true);
    assert(boundary->returnEdge == ScreenEdge::Right);
    assert(std::abs(boundary->edgeMinPos - 0.2) < 1e-6);
    assert(std::abs(boundary->edgeMaxPos - 0.8) < 1e-6);
}

static void testLineFramerPartialAndCoalesced() {
    protocol::LineFramer framer;
    std::vector<std::string> lines;

    const std::string part1 = "{\"eventType\":\"5\",\"position\":{\"x\":12,\"y\":-4}}\n{\"eventType\":\"10\"";
    const std::string part2 = ",\"keyCode\":0,\"hidpage\":7,\"hidusage\":4,\"ModifiersUsage\":[]}\n\n";

    framer.feed(part1.data(), part1.size(), lines);
    assert(lines.size() == 1);
    auto m1 = protocol::parseLine(lines[0]);
    assert(m1.has_value());
    assert(m1->eventType == MacEventType::MouseMoved);
    assert(std::abs(m1->deltaX - 12.0) < 1e-6);
    assert(std::abs(m1->deltaY - (-4.0)) < 1e-6);

    lines.clear();
    framer.feed(part2.data(), part2.size(), lines);
    assert(lines.size() == 2); // second line is empty
    auto m2 = protocol::parseLine(lines[0]);
    assert(m2.has_value());
    assert(m2->eventType == MacEventType::KeyDown);
    assert(m2->macKeyCode == 0);
    assert(m2->hidPage == 7);
    assert(m2->hidUsage == 4);
    assert(m2->modifiersUsage.empty());

    assert(!protocol::parseLine(lines[1]).has_value());
}

static void testScrollAndFlagsChangedParsing() {
    auto scroll = protocol::parseLine(
        "{\"eventType\":\"22\",\"position\":{\"x\":0,\"y\":0},\"scrollDeltaX\":1.5,\"scrollDeltaY\":-3.5,\"scrollContinuous\":true}");
    assert(scroll.has_value());
    assert(scroll->eventType == MacEventType::ScrollWheel);
    assert(std::abs(scroll->scrollDeltaX - 1.5) < 1e-6);
    assert(std::abs(scroll->scrollDeltaY - (-3.5)) < 1e-6);
    assert(scroll->scrollContinuous == true);

    auto sideBtn = protocol::parseLine(
        "{\"eventType\":\"25\",\"position\":{\"x\":0,\"y\":0},\"buttonNumber\":3}");
    assert(sideBtn.has_value());
    assert(sideBtn->eventType == MacEventType::OtherMouseDown);
    assert(sideBtn->buttonNumber == 3);

    auto modDown = protocol::parseLine(
        "{\"eventType\":\"12\",\"keyCode\":56,\"key\":\"modifier\",\"modifierPressed\":true,\"ModifiersUsage\":[225],\"ModifiersPage\":[7]}");
    assert(modDown.has_value());
    assert(modDown->eventType == MacEventType::FlagsChanged);
    assert(modDown->macKeyCode == 56);
    assert(modDown->modifierPressed.has_value() && *modDown->modifierPressed == true);
    assert(modDown->modifiersUsage.size() == 1 && modDown->modifiersUsage[0] == 0xE1);

    auto modUp = protocol::parseLine(
        "{\"eventType\":\"12\",\"keyCode\":56,\"key\":\"modifier\",\"modifierPressed\":false,\"ModifiersUsage\":[],\"ModifiersPage\":[]}");
    assert(modUp.has_value());
    assert(modUp->eventType == MacEventType::FlagsChanged);
    assert(modUp->modifierPressed.has_value() && *modUp->modifierPressed == false);
    assert(modUp->modifiersUsage.empty());
}

static void testBinaryUdpRoundTrip() {
    BinaryUdpPacket moveIn;
    moveIn.seq = 0x12345678u;
    moveIn.kind = BinaryUdpPacket::Kind::MouseMove;
    moveIn.flags = 0;
    moveIn.dx = -42;
    moveIn.dy = 17;

    uint8_t wire[BinaryUdpPacket::kByteSize]{};
    protocol::encodeBinaryUdpPacket(moveIn, wire);
    auto moveOut = protocol::decodeBinaryUdpPacket(wire, sizeof(wire));
    assert(moveOut.has_value());
    assert(moveOut->seq == 0x12345678u);
    assert(moveOut->kind == BinaryUdpPacket::Kind::MouseMove);
    assert(moveOut->dx == -42 && moveOut->dy == 17);

    BinaryUdpPacket scrollIn;
    scrollIn.seq = 0x12345679u;
    scrollIn.kind = BinaryUdpPacket::Kind::Scroll;
    scrollIn.flags = 0x01; // continuous trackpad
    scrollIn.scrollX10 = -25;
    scrollIn.scrollY10 = 120;
    protocol::encodeBinaryUdpPacket(scrollIn, wire);
    auto scrollOut = protocol::decodeBinaryUdpPacket(wire, sizeof(wire));
    assert(scrollOut.has_value());
    assert(scrollOut->isContinuousScroll());
    auto msg = protocol::toRemoteInputMessage(*scrollOut);
    assert(msg.eventType == MacEventType::ScrollWheel);
    assert(msg.scrollContinuous);
    assert(std::abs(msg.scrollDeltaX - (-2.5)) < 1e-6);
    assert(std::abs(msg.scrollDeltaY - 12.0) < 1e-6);

    // Corrupt magic must be rejected
    wire[0] = 0x00;
    assert(!protocol::decodeBinaryUdpPacket(wire, sizeof(wire)).has_value());
}

static void testKeymapCoverageAndModifierSwap() {
    // Letters A, Z
    assert(keymap::hidUsageFromMacKeyCode(0) == 0x04);
    auto keyA = keymap::winKeyFromHidUsage(0x04);
    assert(keyA.has_value() && keyA->scanCode == 0x1E && !keyA->extended);

    assert(keymap::hidUsageFromMacKeyCode(6) == 0x1D);
    auto keyZ = keymap::winKeyFromHidUsage(0x1D);
    assert(keyZ.has_value() && keyZ->scanCode == 0x2C && !keyZ->extended);

    // Extended navigation: Forward Delete (mac 117 -> HID 0x4C -> PS/2 E0 53)
    assert(keymap::hidUsageFromMacKeyCode(117) == 0x4C);
    auto delKey = keymap::winKeyFromHidUsage(0x4C);
    assert(delKey.has_value() && delKey->scanCode == 0x53 && delKey->extended);

    // Arrow Up (mac 126 -> HID 0x52 -> PS/2 E0 48)
    assert(keymap::hidUsageFromMacKeyCode(126) == 0x52);
    auto upKey = keymap::winKeyFromHidUsage(0x52);
    assert(upKey.has_value() && upKey->scanCode == 0x48 && upKey->extended);

    // Modifiers default vs swapped
    auto cmdDefault = keymap::winKeyFromHidUsage(0xE3, false); // Left Win
    assert(cmdDefault.has_value() && cmdDefault->scanCode == 0x5B && cmdDefault->extended);

    auto cmdSwapped = keymap::winKeyFromHidUsage(0xE3, true);  // Left Ctrl
    assert(cmdSwapped.has_value() && cmdSwapped->scanCode == 0x1D && !cmdSwapped->extended);

    auto ctrlSwapped = keymap::winKeyFromHidUsage(0xE0, true); // Left Win
    assert(ctrlSwapped.has_value() && ctrlSwapped->scanCode == 0x5B && ctrlSwapped->extended);
}

static void testConfigSaveAndLoadRoundTrip() {
    const std::string tmpPath = "/tmp/dh_remote_config_roundtrip_test.json";
    std::error_code ec;
    std::filesystem::remove(tmpPath, ec);

    AppConfig out;
    out.udpDiscoveryPort = 53863;
    out.tcpControlPort = 59620;
    out.udpInputPort = 59621;
    out.macHost = "192.168.1.42";
    out.preferPhysicalLan = false;
    out.mouseSensitivity = 1.75;
    out.scrollSensitivity = 0.85;
    out.invertScroll = true;
    out.swapCommandAndControl = true;
    out.syncClipboardToWindows = true;
    out.syncClipboardToMac = false;
    out.enableCtrlAltDelSAS = true;

    assert(saveConfigToFile(tmpPath, out));

    AppConfig in = loadConfigFromFile(tmpPath);
    assert(in.udpDiscoveryPort == 53863);
    assert(in.tcpControlPort == 59620);
    assert(in.udpInputPort == 59621);
    assert(in.macHost == "192.168.1.42");
    assert(in.preferPhysicalLan == false);
    assert(std::abs(in.mouseSensitivity - 1.75) < 1e-6);
    assert(std::abs(in.scrollSensitivity - 0.85) < 1e-6);
    assert(in.invertScroll == true);
    assert(in.swapCommandAndControl == true);
    assert(in.syncClipboardToWindows == true);
    assert(in.syncClipboardToMac == false);
    assert(in.enableCtrlAltDelSAS == true);

    std::filesystem::remove(tmpPath, ec);
}

static void testFileTransferProtocolAndValidation() {
    const std::string validUuid = "123e4567-e89b-12d3-a456-426614174000";
    const std::string offerUuid = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee";

    assert(protocol::isValidUuidString(validUuid));
    assert(!protocol::isValidUuidString("not-a-uuid"));
    assert(!protocol::isValidUuidString("123e4567-e89b-12d3-a456-42661417400g"));

    // Basename security validation
    assert(protocol::isValidTransferBasename("report.pdf"));
    assert(protocol::isValidTransferBasename("測試檔案 2026.png"));
    assert(!protocol::isValidTransferBasename(""));
    assert(!protocol::isValidTransferBasename("."));
    assert(!protocol::isValidTransferBasename(".."));
    assert(!protocol::isValidTransferBasename("dir/file.txt"));
    assert(!protocol::isValidTransferBasename("dir\\file.txt"));
    assert(!protocol::isValidTransferBasename("C:evil.txt"));
    assert(!protocol::isValidTransferBasename("CON"));
    assert(!protocol::isValidTransferBasename("nul.txt"));
    assert(!protocol::isValidTransferBasename("COM1.log"));
    assert(!protocol::isValidTransferBasename("LPT9"));
    assert(!protocol::isValidTransferBasename("trailing."));
    assert(!protocol::isValidTransferBasename("bad<name>.txt"));

    // Manifest rules: 0-byte legal, duplicates rejected (case-insensitive), 2 GiB cap, 64 files cap
    std::vector<FileManifestEntry> okManifest = {
        { "empty.txt", 0 },
        { "中文圖片.png", 54321 }
    };
    assert(protocol::validateFileManifest(okManifest));

    std::vector<FileManifestEntry> dupManifest = {
        { "Photo.jpg", 100 },
        { "photo.jpg", 200 }
    };
    assert(!protocol::validateFileManifest(dupManifest));

    std::vector<FileManifestEntry> overSizeManifest = {
        { "a.bin", protocol::kMaxFileTransferTotalBytes },
        { "b.bin", 1 }
    };
    assert(!protocol::validateFileManifest(overSizeManifest));

    // fileSession V1 & V2 parsing
    auto fs = protocol::parseLine("fileSession:{\"version\":1,\"token\":\"" + validUuid + "\"}\n");
    assert(fs.has_value());
    assert(fs->kind == RemoteInputMessage::Kind::FileSession);
    assert(fs->fileSessionVersion == 1);
    assert(fs->fileSessionToken == validUuid);
    auto fs2 = protocol::parseLine("fileSession:{\"version\":2,\"token\":\"" + validUuid + "\"}\n");
    assert(fs2.has_value() && fs2->fileSessionVersion == 2);
    assert(!protocol::parseLine("fileSession:{\"version\":3,\"token\":\"" + validUuid + "\"}\n").has_value());
    assert(!protocol::parseLine("fileSession:{\"version\":1,\"token\":\"bad\"}\n").has_value());

    // fileOffer (clipboard & shelf targets)
    auto fo = protocol::parseLine(
        "fileOffer:{\"id\":\"" + offerUuid + "\",\"target\":\"shelf\",\"files\":[{\"name\":\"foo.pdf\",\"size\":12345},{\"name\":\"zero.bin\",\"size\":0}]}\n");
    assert(fo.has_value());
    assert(fo->kind == RemoteInputMessage::Kind::FileOffer);
    assert(fo->fileOfferId == offerUuid);
    assert(fo->fileOfferTarget == "shelf");
    assert(fo->fileOfferFiles.size() == 2);
    assert(fo->fileOfferFiles[0].name == "foo.pdf" && fo->fileOfferFiles[0].size == 12345);
    assert(fo->fileOfferFiles[1].name == "zero.bin" && fo->fileOfferFiles[1].size == 0);
    assert(!protocol::parseLine(
        "fileOffer:{\"id\":\"" + offerUuid + "\",\"files\":[{\"name\":\"../evil\",\"size\":10}]}\n").has_value());

    // shelfRemove, shelfClear, clipboardSync, clipboardHistory
    auto sr = protocol::parseLine(protocol::makeShelfRemoveMessage("foo.pdf"));
    assert(sr.has_value() && sr->kind == RemoteInputMessage::Kind::ShelfRemove && sr->shelfFileName == "foo.pdf");
    auto sc = protocol::parseLine(protocol::makeShelfClearMessage());
    assert(sc.has_value() && sc->kind == RemoteInputMessage::Kind::ShelfClear);
    auto cs = protocol::parseLine("clipboardSync:{\"text\":\"line1\\nline2\"}\n");
    assert(cs.has_value() && cs->kind == RemoteInputMessage::Kind::ClipboardSync && cs->clipboardText == "line1\nline2");
    auto ch = protocol::parseLine("clipboardHistory:{\"items\":[\"alpha\",\"beta\"]}\n");
    assert(ch.has_value() && ch->kind == RemoteInputMessage::Kind::ClipboardHistory &&
           ch->clipboardHistoryItems.size() == 2 && ch->clipboardHistoryItems[0] == "alpha" && ch->clipboardHistoryItems[1] == "beta");

    // Relative folder paths + empty directories + ancestor collision rejection
    assert(protocol::isValidTransferRelativePath("MyFolder/sub/file.txt"));
    assert(protocol::isValidTransferRelativePath("專案/文件/README.md"));
    assert(!protocol::isValidTransferRelativePath("/leading/slash.txt"));
    assert(!protocol::isValidTransferRelativePath("trailing/slash/"));
    assert(!protocol::isValidTransferRelativePath("MyFolder/../escape.txt"));
    assert(!protocol::isValidTransferRelativePath("MyFolder/CON/a.txt"));
    assert(protocol::topLevelSegmentOf("MyFolder/sub/file.txt") == "MyFolder");

    std::vector<FileManifestEntry> folderManifest = {
        { "Project/README.md", 128, false },
        { "Project/src/main.cpp", 4096, false },
        { "Project/empty_dir", 0, true }
    };
    assert(protocol::validateFileManifest(folderManifest));

    // File/folder ancestor collision must be rejected
    std::vector<FileManifestEntry> collideManifest = {
        { "Project/sub", 10, false },
        { "Project/sub/child.txt", 20, false }
    };
    assert(!protocol::validateFileManifest(collideManifest));

    // fileOffer with nested folder & empty dir
    auto foFolder = protocol::parseLine(
        "fileOffer:{\"id\":\"" + offerUuid + "\",\"target\":\"shelf\",\"files\":[{\"name\":\"Project/a.txt\",\"size\":5},{\"name\":\"Project/empty\",\"size\":0,\"isDir\":true}]}\n");
    assert(foFolder.has_value() && foFolder->fileOfferFiles.size() == 2);
    assert(!foFolder->fileOfferFiles[0].isDir && foFolder->fileOfferFiles[1].isDir);

    auto upFolderHdr = protocol::makeFileChannelUploadHeader(validUuid, offerUuid, "shelf", folderManifest);
    assert(upFolderHdr.find("\"name\":\"Project/empty_dir\",\"size\":0,\"isDir\":true") != std::string::npos);

    // fileChannel header formatting
    auto dlHdr = protocol::makeFileChannelDownloadHeader(validUuid, offerUuid);
    assert(dlHdr == "fileChannel:{\"token\":\"" + validUuid + "\",\"id\":\"" + offerUuid + "\",\"mode\":\"download\"}\n");

    auto upClipHdr = protocol::makeFileChannelUploadHeader(validUuid, offerUuid, "clipboard", okManifest);
    assert(upClipHdr.find("\"mode\":\"upload\",\"action\":\"clipboard\"") != std::string::npos);
    assert(upClipHdr.find("\"name\":\"empty.txt\",\"size\":0") != std::string::npos);

    auto upShelfHdr = protocol::makeFileChannelUploadHeader(validUuid, offerUuid, "shelf", okManifest);
    assert(upShelfHdr.find("\"mode\":\"upload\",\"action\":\"shelf\"") != std::string::npos);

    // fileReady / fileDone / fileError responses
    auto rReady = protocol::parseFileChannelResponse("fileReady:{\"id\":\"" + offerUuid + "\"}\n");
    assert(rReady.kind == FileChannelResponseKind::FileReady && rReady.id == offerUuid);
    auto rDone = protocol::parseFileChannelResponse("fileDone:{}\n");
    assert(rDone.kind == FileChannelResponseKind::FileDone);
    auto rErr = protocol::parseFileChannelResponse("fileError:{\"error\":\"quota exceeded\"}\n");
    assert(rErr.kind == FileChannelResponseKind::FileError && rErr.errorMessage == "quota exceeded");
}

int main() {
    testHandshakeAndClipboardFormat();
    testLineFramerPartialAndCoalesced();
    testScrollAndFlagsChangedParsing();
    testBinaryUdpRoundTrip();
    testKeymapCoverageAndModifierSwap();
    testConfigSaveAndLoadRoundTrip();
    testFileTransferProtocolAndValidation();
    std::cout << "All DynamicHelper WindowsRemoteClient protocol, keymap, config & file transfer tests PASSED!\n";
    return 0;
}
