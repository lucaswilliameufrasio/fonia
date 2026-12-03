// Compile as a standalone test translation unit to exercise the real callback.
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#include <assert.h>

static const AudioObjectID fixture = 0xfffffffe;
static AudioObjectPropertySelector supported;
static Boolean adjustable;
static float fixtureVolume;
static Boolean channelMode;
static float channelVolume[9];
static BOOL mainElement(const AudioObjectPropertyAddress *address) {
    return address->mElement == kAudioObjectPropertyElementMain && address->mSelector == supported;
}
static BOOL channelElement(const AudioObjectPropertyAddress *address) {
    return channelMode && address->mSelector == kAudioDevicePropertyVolumeScalar && address->mElement >= 1 && address->mElement <= 2;
}
static OSStatus canWrite(AudioObjectID device, const AudioObjectPropertyAddress *address, Boolean *result) {
    if (device != fixture) { return AudioObjectIsPropertySettable(device, address, result); }
    if (channelElement(address)) {
        *result = true;
        return noErr;
    }
    if (!mainElement(address)) { return kAudioHardwareUnknownPropertyError; }
    *result = adjustable;
    return noErr;
}
static OSStatus getData(AudioObjectID device, const AudioObjectPropertyAddress *address, UInt32 qualifierSize,
                        const void *qualifier, UInt32 *size, void *data) {
    if (device != fixture) { return AudioObjectGetPropertyData(device, address, qualifierSize, qualifier, size, data); }
    assert(*size == sizeof(float));
    if (channelElement(address)) {
        *(float *)data = channelVolume[address->mElement];
        return noErr;
    }
    assert(mainElement(address));
    *(float *)data = fixtureVolume;
    return noErr;
}
static OSStatus setData(AudioObjectID device, const AudioObjectPropertyAddress *address, UInt32 qualifierSize,
                        const void *qualifier, UInt32 size, const void *data) {
    if (device != fixture) { return AudioObjectSetPropertyData(device, address, qualifierSize, qualifier, size, data); }
    assert(size == sizeof(float));
    if (channelElement(address)) {
        channelVolume[address->mElement] = *(const float *)data;
        return noErr;
    }
    assert(adjustable && mainElement(address));
    fixtureVolume = *(const float *)data;
    return noErr;
}
#define AudioObjectIsPropertySettable canWrite
#define AudioObjectGetPropertyData getData
#define AudioObjectSetPropertyData setData
#import "Audio.m"

int main(void) {
    @autoreleasepool {
        float microphone[] = {1, 1, 1, 1};
        float tap[] = {1, -1, .5, -.25};
        float left[2] = {}, right[2] = {};
        struct { UInt32 count; AudioBuffer buffers[2]; } inputs = {
            2, {{1, sizeof(microphone), microphone}, {2, sizeof(tap), tap}}
        }, outputs = {2, {{1, sizeof(left), left}, {1, sizeof(right), right}}};
        _Atomic(float) gain = .5;
        render(0, NULL, (AudioBufferList *)&inputs, NULL, (AudioBufferList *)&outputs, NULL, &gain);
        assert(left[0] == .5 && right[0] == -.5 && left[1] == .25 && right[1] == -.125);
        atomic_store(&gain, 0);
        render(0, NULL, (AudioBufferList *)&inputs, NULL, (AudioBufferList *)&outputs, NULL, &gain);
        assert(!left[0] && !right[0] && !left[1] && !right[1]);
        assert(FoniaProcesses() != nil);
        assert(FoniaVolume(kAudioObjectUnknown) < 0);
        AudioObjectPropertySelector selectors[] = { kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar };
        for (int i = 0; i < 2; i++) {
            supported = selectors[i];
            adjustable = true;
            fixtureVolume = .25f;
            assert(FoniaVolume(fixture) == .25f);
            assert(FoniaSetVolume(fixture, .75f) && FoniaVolume(fixture) == .75f);
            adjustable = false;
            assert(FoniaVolume(fixture) < 0 && !FoniaSetVolume(fixture, .5f));
        }
        supported = 0;
        assert(FoniaVolume(fixture) < 0 && !FoniaSetVolume(fixture, .5f));
        channelMode = true;
        channelVolume[1] = .4f;
        channelVolume[2] = .4f;
        assert(FoniaVolume(fixture) == .4f);
        assert(FoniaSetVolume(fixture, .2f));
        assert(channelVolume[1] == .2f && channelVolume[2] == .2f);
        assert(FoniaOwnAggregate(@"Fonia • reprodução"));
        assert(!FoniaOwnAggregate(@"BlackHole 2ch"));
        assert(FoniaOwnTap(@"Fonia"));
        assert(!FoniaOwnTap(@"Fonia • reprodução"));
        FoniaObserve(^{});
        dispatch_group_t group = dispatch_group_create();
        dispatch_queue_t concurrent = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        for (int index = 0; index < 16; index++) {
            dispatch_group_async(group, concurrent, ^{
                audioChanged(0, 0, NULL, NULL);
            });
        }
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        FoniaIgnore();
    }
    return 0;
}
