// Runs the audio HAL's call audio (DohaCallAudio, patches/hardware/interfaces) with its
// real worker thread against a mock sound card. See doha-call-audio-hal-selftest.sh.
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <map>
#include <mutex>
#include <string>
#include <sys/stat.h>
#include <thread>
#include <vector>

#include "DohaCallAudio.h"
#include "stub.h"

using namespace std::chrono_literals;

struct mixer {};
struct pcm {};
struct mixer_ctl {
    std::string name;
    int value, max;
};

namespace {

constexpr char kEar[] = "RCV Digital PCM Volume";
constexpr char kEarAnalog[] = "RCV Analog PCM Volume";
constexpr char kSpk[] = "SPK Digital PCM Volume";
constexpr char kEarSwitch[] = "Earpiece Switch";
constexpr char kSpkSwitch[] = "Speaker Switch";
constexpr char kSpkRoute[] = "PRI_MI2S_RX Voice Mixer VoiceMMode1";
constexpr char kHphRoute[] = "RX_CODEC_DMA_RX_0 Voice Mixer VoiceMMode1";
constexpr char kHphLeft[] = "HPHL Volume";
constexpr char kHphRight[] = "HPHR Volume";
constexpr char kMicMux[] = "TX SMIC MUX0";
constexpr char kMain[] = "ADC1_MIXER Switch";
constexpr char kHeadset[] = "ADC2_MIXER Switch";

std::mutex gLock;
std::map<std::string, mixer_ctl> gCtl;
int gEarProperty = -1;
int gPeak = 0;  // highest earpiece digital gain while its switch was on
int gBoth = 0;  // times both switches were on
int gRefused = 0;
int gPcms = 0;
int gOpened = 0;         // PCMs, ever
int gHphPeak = 0;        // highest headphone gain while a call was routed there
int gBothRoutes = 0;     // times a call was routed to the speaker and the headphones
bool gNoJack = false;    // a kernel without the headphone jack
std::string gHph = "ok";       // vendor.doha.audio.hph
bool gHphOtherCard = false;    // ... is of the card before this one

void card(int earMax) {
    std::lock_guard l(gLock);
    gCtl.clear();
    const auto add = [](const std::string& n, int v, int max) { gCtl[n] = {n, v, max}; };
    add(kEar, 577, earMax);
    add(kEarAnalog, 1, 4);
    add(kSpk, 769, 913);
    add("SPK Analog PCM Volume", 10, 20);
    add(kEarSwitch, 0, 1);
    add(kSpkSwitch, 1, 1);
    add(kHphLeft, 20, 20);
    add(kHphRight, 20, 20);
}

int get(const char* name) {
    std::lock_guard l(gLock);
    const auto it = gCtl.find(name);
    return it == gCtl.end() ? 0 : it->second.value;
}

int hphPeak() {  // since the last call
    std::lock_guard l(gLock);
    const int p = gHphPeak;
    gHphPeak = 0;
    return p;
}

int opened() {
    std::lock_guard l(gLock);
    return gOpened;
}

int peak() {  // since the last call
    std::lock_guard l(gLock);
    const int p = gPeak;
    gPeak = gCtl[kEarSwitch].value ? gCtl[kEar].value : 0;
    return p;
}

int failures = 0, passes = 0;
void check(const char* what, int is, int want) {
    if (is == want) {
        passes++;
        return;
    }
    failures++;
    printf("FAIL %s: %d, want %d\n", what, is, want);
}

}  // namespace

extern "C" {
int acquire_wake_lock(int, const char*) { return 0; }
int release_wake_lock(const char*) { return 0; }
struct mixer* mixer_open(unsigned int) { return new mixer; }
void mixer_close(struct mixer* m) { delete m; }
const char* mixer_get_name(const struct mixer*) { return "Motorola-doha"; }
struct mixer_ctl* mixer_get_ctl_by_name(struct mixer*, const char* n) {
    std::lock_guard l(gLock);
    if (gNoJack && std::string(n) == kHphRoute) return nullptr;
    // The routes and the microphone: any value goes.
    return &gCtl.try_emplace(n, mixer_ctl{n, 0, 1000}).first->second;
}
unsigned int mixer_ctl_get_num_values(const struct mixer_ctl*) { return 1; }
int mixer_ctl_get_value(const struct mixer_ctl* c, unsigned int) {
    std::lock_guard l(gLock);
    return c->value;
}
int mixer_ctl_set_value(struct mixer_ctl* c, unsigned int, int v) {
    std::lock_guard l(gLock);
    if (v < 0 || v > c->max) {
        gRefused++;
        return -22;
    }
    c->value = v;
    if (gCtl[kEarSwitch].value) gPeak = std::max(gPeak, gCtl[kEar].value);
    if (gCtl[kEarSwitch].value && gCtl[kSpkSwitch].value) gBoth++;
    const auto routed = [](const char* route) {
        const auto it = gCtl.find(route);  // not [], which would add it with a maximum of 0
        return it != gCtl.end() && it->second.value != 0;
    };
    if (routed(kHphRoute)) {
        gHphPeak = std::max({gHphPeak, gCtl[kHphLeft].value, gCtl[kHphRight].value});
        if (routed(kSpkRoute)) gBothRoutes++;
    }
    return 0;
}
int mixer_ctl_set_enum_by_string(struct mixer_ctl* c, const char* v) {
    std::lock_guard l(gLock);
    if (c->name == kMicMux) c->value = v[strlen(v) - 1] - '0';  // SWR_MIC0, SWR_MIC2
    return 0;
}
int mixer_ctl_get_range_max(const struct mixer_ctl* c) { return c ? c->max : -22; }
struct pcm* pcm_open(unsigned int, unsigned int, unsigned int, const struct pcm_config*) {
    std::lock_guard l(gLock);
    gPcms++;
    gOpened++;
    return new pcm;
}
int pcm_close(struct pcm* p) {
    std::lock_guard l(gLock);
    gPcms--;
    delete p;
    return 0;
}
int pcm_is_ready(const struct pcm*) { return 1; }
int pcm_prepare(struct pcm*) { return 0; }
const char* pcm_get_error(const struct pcm*) { return ""; }
}

namespace android::base {
std::string GetProperty(const std::string& key, const std::string& def) {
    std::lock_guard l(gLock);
    if (key == "vendor.doha.audio.hph") return gHph;
    if (key != "vendor.doha.audio.hph_card") return def;
    struct stat st;
    if (stat(CONTROL_NODE, &st) != 0) return def;
    return std::to_string(st.st_ino + (gHphOtherCard ? 1 : 0));
}
bool GetBoolProperty(const std::string&, bool def) { return def; }
int GetIntProperty(const std::string& key, int def, int min, int max) {
    std::lock_guard l(gLock);
    if (key != "vendor.doha.callaudio.earpiece_volume" || gEarProperty < 0) return def;
    return gEarProperty < min || gEarProperty > max ? def : gEarProperty;
}
}  // namespace android::base

int main() {
    // The settle time is 500 ms. `soon` is well before its end, `later` well after.
    const auto soon = [] { std::this_thread::sleep_for(150ms); };
    const auto later = [] { std::this_thread::sleep_for(700ms); };
    constexpr int kThird = 662;  // 817 - 2/3 of 29 dB: the most before a volume is known
    card(817);
    using Output = aidl::android::hardware::audio::core::primary::DohaCallAudio::Output;
    auto& a = aidl::android::hardware::audio::core::primary::DohaCallAudio::getInstance();
    const auto hangUp = [&] {
        a.setMode(false, false);
        a.setOutput(Output::SPEAKER);
        soon();
        check("hung up: earpiece off", get(kEarSwitch), 0);
        check("hung up: speaker on", get(kSpkSwitch), 1);
        check("hung up: earpiece gain idle", get(kEar), 577);
        check("hung up: earpiece analog idle", get(kEarAnalog), 1);
        check("hung up: PCMs closed", gPcms, 0);
        peak();
    };
    soon();

    // A new HAL process that has no volume yet: a third, also after the settle time.
    a.setMode(true, false);
    a.setOutput(Output::EARPIECE);
    soon();
    check("no volume yet: on the earpiece", get(kEarSwitch), 1);
    later();
    check("no volume yet: gain", get(kEar), kThird);
    check("no volume yet: peak", peak(), kThird);
    // The volume keys, each step at once.
    const struct {
        int index, ear, spk;
    } steps[] = {{15, 817, 673}, {12, 771, 641}, {9, 724, 609}, {6, 678, 577}, {3, 631, 545}, {1, 600, 524}};
    for (const auto& s : steps) {
        a.setVoiceVolume(s.index / 15.0f);
        soon();
        check("volume step: earpiece", get(kEar), s.ear);
        check("volume step: speaker", get(kSpk), s.spk);
    }
    check("in a call: analog", get(kEarAnalog), 4);
    hangUp();

    // Bluetooth headset (volume always 1) to the earpiece, whose own volume is 5 of 15
    // and comes a moment later: never above a third.
    a.setMode(true, false);
    a.setVoiceVolume(1.0f);
    soon();
    a.setOutput(Output::EARPIECE);
    std::this_thread::sleep_for(50ms);
    a.setVoiceVolume(5 / 15.0f);
    later();
    check("Bluetooth to earpiece at 5: gain", get(kEar), kThird);
    check("Bluetooth to earpiece at 5: peak", peak(), kThird);
    hangUp();

    // Speaker at 15 to the earpiece at 3, then back: the speaker's volume never
    // reaches the earpiece, also when both changes are handled at once.
    a.setMode(true, false);
    a.setVoiceVolume(1.0f);
    soon();
    check("speaker at 15", get(kSpk), 673);
    a.setOutput(Output::EARPIECE);
    a.setVoiceVolume(3 / 15.0f);
    later();
    check("speaker 15 to earpiece 3: gain", get(kEar), 631);
    check("speaker 15 to earpiece 3: peak", peak() <= kThird, 1);
    a.setOutput(Output::SPEAKER);
    a.setVoiceVolume(1.0f);
    soon();
    check("back on the speaker at 15", get(kSpk), 673);
    check("back on the speaker: earpiece off", get(kEarSwitch), 0);
    check("back on the speaker: earpiece peak", peak(), 631);

    // Both at 15: the framework sends nothing. A third first, 15 after the settle time.
    a.setOutput(Output::EARPIECE);
    soon();
    check("unchanged volume, settling: gain", get(kEar), kThird);
    later();
    check("unchanged volume, settled: gain", get(kEar), 817);
    check("unchanged volume, settled: speaker", get(kSpk), 673);

    // The volume before the timer, higher than a third: at once, and it stays.
    a.setOutput(Output::SPEAKER);
    soon();
    a.setOutput(Output::EARPIECE);
    soon();
    a.setVoiceVolume(12 / 15.0f);
    std::this_thread::sleep_for(100ms);
    check("volume before the timer: at once", get(kEar), 771);
    later();
    check("volume before the timer: not raised later", get(kEar), 771);
    // The same value sent again counts as well.
    a.setOutput(Output::SPEAKER);
    soon();
    a.setOutput(Output::EARPIECE);
    soon();
    a.setVoiceVolume(12 / 15.0f);
    std::this_thread::sleep_for(100ms);
    check("same volume again before the timer: at once", get(kEar), 771);
    a.setVoiceVolume(1.0f);
    // To the speaker and back before the timer: the time starts again.
    a.setOutput(Output::SPEAKER);
    soon();
    peak();
    a.setOutput(Output::EARPIECE);
    std::this_thread::sleep_for(350ms);
    a.setOutput(Output::SPEAKER);
    std::this_thread::sleep_for(50ms);
    a.setOutput(Output::EARPIECE);
    std::this_thread::sleep_for(300ms);
    check("device switch restarts the timer: gain", get(kEar), kThird);
    check("device switch restarts the timer: peak", peak(), kThird);
    hangUp();

    // Hung up before the timer: nothing happens afterwards.
    a.setMode(true, false);
    a.setOutput(Output::EARPIECE);
    soon();
    hangUp();
    later();
    check("hung up before the timer: gain", get(kEar), 577);
    check("hung up before the timer: peak", peak(), 0);

    // The next call starts low again, whatever the last volume was.
    a.setMode(true, false);
    a.setOutput(Output::EARPIECE);
    soon();
    check("next call: peak", peak(), kThird);
    hangUp();

    // VoIP: AudioFlinger scales the samples, the amplifier is at the top at once.
    a.setMode(false, true);
    a.setOutput(Output::EARPIECE);
    soon();
    check("VoIP: earpiece on", get(kEarSwitch), 1);
    check("VoIP: gain", get(kEar), 817);
    hangUp();

    // The test property, and values that it refuses.
    for (const auto& [property, want] : std::vector<std::pair<int, int>>{{769, 769}, {793, 793}, {900, 817}}) {
        {
            std::lock_guard l(gLock);
            gEarProperty = property;
        }
        a.setMode(true, false);
        a.setOutput(Output::EARPIECE);
        a.setVoiceVolume(1.0f);
        soon();
        check("property: gain", get(kEar), want);
        hangUp();
    }
    gEarProperty = -1;

    check("nothing refused so far", gRefused, 0);
    check("never both amplifiers", gBoth, 0);

    // A kernel without patch 0264 stops at 769: stay on the earpiece, at 769.
    {
        std::lock_guard l(gLock);
        gCtl[kEar].max = 769;
    }
    a.setMode(true, false);
    a.setOutput(Output::EARPIECE);
    a.setVoiceVolume(1.0f);
    soon();
    check("old kernel: earpiece on", get(kEarSwitch), 1);
    check("old kernel: gain", get(kEar), 769);
    check("old kernel: nothing refused", gRefused, 0);
    hangUp();

    // Headphone jack. A headset: its port, its microphone, and never the speaker's volume.
    const auto where = [&](const char* what, int spk, int hph, int mic) {
        const std::string w = what;
        check((w + ": speaker route").c_str(), get(kSpkRoute), spk);
        check((w + ": headphone route").c_str(), get(kHphRoute), hph);
        check((w + ": mic mux").c_str(), get(kMicMux), mic);
        check((w + ": main mic").c_str(), get(kMain), mic == 0);
        check((w + ": headset mic").c_str(), get(kHeadset), mic == 2);
        check((w + ": earpiece off").c_str(), get(kEarSwitch), 0);
        check((w + ": PCMs").c_str(), gPcms, 2);
    };
    card(817);
    hphPeak();
    a.setVoiceVolume(1.0f);
    a.setMode(true, false);
    a.setOutput(Output::HEADSET);
    soon();
    where("headset call", 0, 1, 2);
    constexpr int kHphThird = 11;  // 20 - 2/3 of 14 steps
    check("headset, no volume yet: left", get(kHphLeft), kHphThird);
    check("headset, no volume yet: right", get(kHphRight), kHphThird);
    check("headset, no volume yet: peak", hphPeak(), kHphThird);
    const std::pair<int, int> hphSteps[] = {{3, 9}, {1, 7}, {15, 20}, {8, 13}};
    int before = opened();
    for (const auto& [index, gain] : hphSteps) {
        a.setVoiceVolume(index / 15.0f);
        soon();
        check("headset volume step: left", get(kHphLeft), gain);
        check("headset volume step: right", get(kHphRight), gain);
    }
    check("headset volume step: call not restarted", opened(), before);
    // The speaker button, and back: the session starts again on the other port.
    a.setOutput(Output::SPEAKER);
    soon();
    where("speaker button", 1, 0, 0);
    check("speaker button: restarted once", opened(), before + 2);
    check("speaker button: speaker gain", get(kSpk), 673 - 75);
    a.setOutput(Output::HEADSET);
    soon();
    where("back on the headset", 0, 1, 2);
    // Unplugged: to the earpiece.
    a.setOutput(Output::EARPIECE);
    soon();
    check("unplugged: speaker port", get(kSpkRoute), 1);
    check("unplugged: headphone route", get(kHphRoute), 0);
    check("unplugged: earpiece", get(kEarSwitch), 1);
    check("unplugged: main mic", get(kMain), 1);
    // Headphones without a microphone plugged in during the call.
    a.setOutput(Output::HEADPHONES);
    soon();
    where("headphones without mic", 0, 1, 0);
    // A recording doesn't take the call's microphone.
    a.selectRecordingMic(true);
    where("recording in a call", 0, 1, 0);
    a.setMicMute(true);
    soon();
    check("muted", get("TX_DEC0 Volume"), 0);
    a.setMicMute(false);
    hangUp();
    check("after the call: headphone route", get(kHphRoute), 0);
    check("after the call: speaker route", get(kSpkRoute), 0);
    check("after the call: headphone gain", get(kHphLeft), 20);
    check("never both ports", gBothRoutes, 0);

    // The headphones' path isn't set up (#224): never a call into it.
    const auto hph = [](const char* state, bool otherCard = false) {
        std::lock_guard l(gLock);
        gHph = state;
        gHphOtherCard = otherCard;
    };
    const auto onEarpiece = [&](const char* what) {
        const std::string w = what;
        check((w + ": headphone route").c_str(), get(kHphRoute), 0);
        check((w + ": speaker port").c_str(), get(kSpkRoute), 1);
        check((w + ": earpiece").c_str(), get(kEarSwitch), 1);
        check((w + ": main mic").c_str(), get(kMain), 1);
        check((w + ": PCMs").c_str(), gPcms, 2);
    };
    const auto seconds = [](int s) { std::this_thread::sleep_for(s * 1000ms + 200ms); };
    for (const char* state : {"off", "error", "none"}) {
        hph(state);
        a.setMode(true, false);
        a.setOutput(Output::HEADSET);
        soon();
        onEarpiece(state);
        hangUp();
    }
    // A new card whose path isn't there yet, for longer than three attempts take.
    before = opened();
    hph("ok", true);
    a.setMode(true, false);
    a.setOutput(Output::HEADSET);
    seconds(3);
    check("other card's ok: no call yet", opened(), before);
    hph("busy");
    seconds(1);
    check("busy: no call yet", opened(), before);
    hph("ok");
    seconds(1);
    where("ok after the wait", 0, 1, 2);
    check("ok after the wait: started once", opened(), before + 2);
    // doha-audio-init runs again: the call stays; then it fails, and works again.
    hph("busy");
    seconds(1);
    where("busy in a call", 0, 1, 2);
    hph("off");
    seconds(1);
    onEarpiece("off in a call");
    hph("busy");
    seconds(1);
    onEarpiece("busy on the earpiece");
    hph("ok");
    seconds(1);
    where("ok in a call", 0, 1, 2);
    hangUp();
    // Hung up, or on the speaker, while it waits.
    before = opened();
    hph("busy");
    a.setMode(true, false);
    a.setOutput(Output::HEADSET);
    soon();
    hangUp();
    check("hung up while waiting: no call", opened(), before);
    a.setMode(true, false);
    a.setOutput(Output::HEADSET);
    soon();
    a.setOutput(Output::SPEAKER);
    soon();
    where("speaker button while waiting", 1, 0, 0);
    // Plugged in now: on the speaker until the wait is over, then the earpiece.
    a.setOutput(Output::HEADSET);
    soon();
    where("plugged in, busy", 1, 0, 0);
    seconds(11);  // looked at once a second
    onEarpiece("no result after 10 s");
    hangUp();
    hph("ok");
    check("without a path: nothing refused", gRefused, 0);
    check("without a path: never both ports", gBothRoutes, 0);

    // Outside a call headphones are the streams' business; only the recording's mic.
    before = opened();
    a.setOutput(Output::HEADSET);
    a.selectRecordingMic(true);
    soon();
    check("recording: headset mic", get(kHeadset), 1);
    check("recording: main mic off", get(kMain), 0);
    check("recording: mux", get(kMicMux), 2);
    a.selectRecordingMic(false);
    check("recording: built-in mic", get(kMain), 1);
    check("recording: headset mic off", get(kHeadset), 0);
    a.setMode(false, true);  // VoIP is a stream too
    soon();
    check("VoIP on the headset: no voice PCMs", opened(), before);
    check("VoIP on the headset: gain", get(kHphLeft), 20);
    a.setMode(false, false);
    a.setOutput(Output::SPEAKER);
    check("headphones: nothing refused", gRefused, 0);

    // A kernel without the jack: calls on the speaker as before.
    {
        std::lock_guard l(gLock);
        gNoJack = true;
        gCtl[kHphLeft].value = 5;
    }
    a.setMode(true, false);
    soon();
    check("no jack: speaker route", get(kSpkRoute), 1);
    hangUp();
    check("no jack: headphone gain untouched", get(kHphLeft), 5);

    printf("call-audio-hal selftest: %d passed, %d failed\n", passes, failures);
    fflush(stdout);
    std::_Exit(failures ? 1 : 0);  // the worker thread never ends
}
