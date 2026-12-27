// Stand-ins for the Android and tinyalsa headers that DohaCallAudio.cpp includes
// (doha-call-audio-hal-selftest.sh).
#pragma once
#include <sstream>
#include <string>
struct NullLog {
    std::ostringstream s;
    template <typename T>
    NullLog& operator<<(const T& v) {
        s << v;
        return *this;
    }
};
#define LOG(level) NullLog()
namespace android::base {
std::string GetProperty(const std::string& key, const std::string& def);
bool GetBoolProperty(const std::string& key, bool def);
int GetIntProperty(const std::string& key, int def, int min, int max);
}  // namespace android::base
#define PARTIAL_WAKE_LOCK 1
#define PCM_OUT 0
#define PCM_IN 1
enum pcm_format { PCM_FORMAT_S16_LE };
struct pcm_config {
    unsigned int channels, rate, period_size, period_count;
    enum pcm_format format;
};
struct mixer;
struct mixer_ctl;
struct pcm;
extern "C" {
int acquire_wake_lock(int, const char*);
int release_wake_lock(const char*);
struct mixer* mixer_open(unsigned int);
void mixer_close(struct mixer*);
const char* mixer_get_name(const struct mixer*);
struct mixer_ctl* mixer_get_ctl_by_name(struct mixer*, const char*);
unsigned int mixer_ctl_get_num_values(const struct mixer_ctl*);
int mixer_ctl_get_value(const struct mixer_ctl*, unsigned int);
int mixer_ctl_set_value(struct mixer_ctl*, unsigned int, int);
int mixer_ctl_set_enum_by_string(struct mixer_ctl*, const char*);
int mixer_ctl_get_range_max(const struct mixer_ctl*);
struct pcm* pcm_open(unsigned int, unsigned int, unsigned int, const struct pcm_config*);
int pcm_close(struct pcm*);
int pcm_is_ready(const struct pcm*);
int pcm_prepare(struct pcm*);
const char* pcm_get_error(const struct pcm*);
}
