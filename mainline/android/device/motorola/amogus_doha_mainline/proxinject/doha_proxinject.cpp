/*
 * Feeds proximity values into SensorService (doha_android#268, #225), so
 * the proximity screen-off path can be tested without a call. Test tool,
 * userdebug only.
 *
 *   doha_proxinject near|far SECONDS
 *
 * Needs SensorService in HAL_BYPASS_REPLAY_DATA_INJECTION mode first:
 *   dumpsys sensorservice hal_bypass_replay_data_injection doha_proxinject
 * (the script does this). SensorService refuses the mode with INVALID_OPERATION
 * when ro.build.type is "user", which LineageOS's init forces on every build;
 * patches/frameworks/native/0001 makes it read ro.system.build.type instead.
 * That mode never calls our HAL (SscSensors has no data injection): the
 * service reads events from its own queue instead of the HAL's, so real
 * proximity events stop until `dumpsys sensorservice enable`. Injected
 * events then reach every client that enabled the proximity sensor,
 * system_server's display code included.
 *
 * Exit codes: 0 done, 1 no sensor/connection/inject failure, 2 usage. The tool
 * never restores the mode itself (a SIGTERM just ends it): the caller must run
 * `dumpsys sensorservice enable` on every exit path (prox-screenoff-test.sh does).
 *
 * The value is re-sent every 200 ms for SECONDS: the display code may
 * enable the sensor after the first event, and the sensor is on-change.
 * near = 0, far = the sensor's maximum range (the framework treats a
 * value below the range, and below 5 cm, as near).
 */
#include <sensor/Sensor.h>
#include <sensor/SensorEventQueue.h>
#include <sensor/SensorManager.h>
#include <utils/String16.h>
#include <utils/String8.h>
#include <utils/Timers.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

using namespace android;

// SensorService::HAL_BYPASS_REPLAY_DATA_INJECTION (services/sensorservice)
static const int kHalBypassMode = 4;
static const char* kPkg = "doha_proxinject";

// SECONDS: 1..3600, digits only, no leading zero, no sign (atoi gave 0 for
// "abc" and wrapped for huge values; a 0 or negative loop "succeeded" at once).
// Returns -1 when invalid.
static int parseSeconds(const char* s) {
    if (!s || s[0] < '1' || s[0] > '9') return -1;
    long v = 0;
    for (const char* p = s; *p; p++) {
        if (*p < '0' || *p > '9') return -1;
        v = v * 10 + (*p - '0');
        if (v > 3600) return -1;
    }
    return (int)v;
}

int main(int argc, char** argv) {
    int secs = argc == 3 ? parseSeconds(argv[2]) : -1;
    if (argc != 3 || (strcmp(argv[1], "near") && strcmp(argv[1], "far")) || secs < 0) {
        fprintf(stderr, "usage: doha_proxinject near|far SECONDS (1..3600, digits only)\n");
        return 2;
    }
    bool near = !strcmp(argv[1], "near");

    SensorManager& sm = SensorManager::getInstanceForPackage(String16(kPkg));
    Sensor const* const* list;
    ssize_t n = sm.getSensorList(&list);
    const Sensor* prox = nullptr;
    for (ssize_t i = 0; i < n; i++) {
        if (list[i]->getType() != SENSOR_TYPE_PROXIMITY) continue;
        // the framework uses the wake-up variant; keep any as a fallback
        if (!prox || list[i]->isWakeUpSensor()) prox = list[i];
    }
    if (!prox) { fprintf(stderr, "no proximity sensor\n"); return 1; }

    sp<SensorEventQueue> q = sm.createEventQueue(String8(kPkg), kHalBypassMode);
    if (q == nullptr) {
        fprintf(stderr, "no injection connection: is SensorService in "
                        "hal_bypass_replay_data_injection mode for %s?\n", kPkg);
        return 1;
    }
    printf("proximity handle %d (%s, wakeUp=%d, max %.1f): %s for %d s\n",
           prox->getHandle(), prox->getName().c_str(), prox->isWakeUpSensor(),
           prox->getMaxValue(), argv[1], secs);

    for (int i = 0; i < secs * 5; i++) {
        ASensorEvent ev;
        memset(&ev, 0, sizeof(ev));
        ev.version = sizeof(ev);
        ev.sensor = prox->getHandle();
        ev.type = SENSOR_TYPE_PROXIMITY;
        ev.timestamp = systemTime(SYSTEM_TIME_BOOTTIME);
        ev.distance = near ? 0.0f : prox->getMaxValue();
        status_t err = q->injectSensorEvent(ev);
        if (err != NO_ERROR) { fprintf(stderr, "inject failed: %d\n", err); return 1; }
        usleep(200 * 1000);
    }
    return 0;
}
