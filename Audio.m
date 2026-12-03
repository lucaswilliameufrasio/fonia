#import "Audio.h"
#import <libproc.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <AudioToolbox/AudioHardwareService.h>
#import <stdatomic.h>

static OSStatus readValue(AudioObjectID object, UInt32 key, UInt32 scope, void *destination, UInt32 size) {
    AudioObjectPropertyAddress address = { key, scope, 0 };
    return AudioObjectGetPropertyData(object, &address, 0, NULL, &size, destination);
}
static UInt32 number(AudioObjectID object, UInt32 key) {
    UInt32 result = 0;
    readValue(object, key, kAudioObjectPropertyScopeGlobal, &result, sizeof(result));
    return result;
}
static NSString *string(AudioObjectID object, UInt32 key) {
    CFStringRef result = NULL;
    readValue(object, key, kAudioObjectPropertyScopeGlobal, &result, sizeof(result));
    return CFBridgingRelease(result);
}
NSArray<NSNumber *> *FoniaProcesses(void) {
    AudioObjectPropertyAddress address = { kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal, 0 };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(1, &address, 0, NULL, &size) || !size) {
        return @[];
    }
    NSMutableData *storage = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(1, &address, 0, NULL, &size, storage.mutableBytes)) {
        return @[];
    }
    NSMutableArray *result = [NSMutableArray array];
    const UInt32 *items = storage.bytes;
    for (unsigned i = 0; i < size / sizeof(UInt32); i++) {
        [result addObject:@(items[i])];
    }
    return result;
}
int FoniaPID(unsigned int process) { return (int)number(process, kAudioProcessPropertyPID); }
NSString *FoniaExecutablePath(int pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE] = {};
    if (proc_pidpath(pid, path, sizeof(path)) <= 0) { return nil; }
    return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:path length:strlen(path)];
}
NSString *FoniaBundleIdentifier(unsigned int process) {
    return string(process, kAudioProcessPropertyBundleID);
}
BOOL FoniaActive(unsigned int process) { return number(process, kAudioProcessPropertyIsRunningOutput) != 0; }
unsigned int FoniaOutput(void) { return number(1, kAudioHardwarePropertyDefaultOutputDevice); }
unsigned int FoniaInput(void) { return number(1, kAudioHardwarePropertyDefaultInputDevice); }
NSArray<NSNumber *> *FoniaOutputs(void) {
    AudioObjectPropertyAddress address = { kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, 0 };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(1, &address, 0, NULL, &size) || !size) { return @[]; }
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(1, &address, 0, NULL, &size, data.mutableBytes)) { return @[]; }
    NSMutableArray *outputs = [NSMutableArray array];
    const UInt32 *devices = data.bytes;
    AudioObjectPropertyAddress streams = {kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput, 0};
    for (UInt32 i = 0; i < size / sizeof(UInt32); i++) {
        UInt32 bytes = 0;
        if (!AudioObjectGetPropertyDataSize(devices[i], &streams, 0, NULL, &bytes) && bytes &&
            ![string(devices[i], kAudioObjectPropertyName) isEqualToString:@"Fonia • reprodução"]) {
            [outputs addObject:@(devices[i])];
        }
    }
    return outputs;
}
NSString *FoniaOutputName(unsigned int device) { return string(device, kAudioObjectPropertyName) ?: @"Sem saída"; }
static BOOL scalarAt(unsigned int device, AudioObjectPropertySelector selector, UInt32 element, float *value) {
    AudioObjectPropertyAddress address = { selector, kAudioDevicePropertyScopeOutput, element };
    Boolean writable = false;
    UInt32 size = sizeof(*value);
    if (AudioObjectIsPropertySettable(device, &address, &writable) || !writable) {
        return NO;
    }
    return AudioObjectGetPropertyData(device, &address, 0, NULL, &size, value) == noErr;
}
static BOOL writeScalar(unsigned int device, AudioObjectPropertySelector selector, UInt32 element, float value) {
    AudioObjectPropertyAddress address = { selector, kAudioDevicePropertyScopeOutput, element };
    Boolean writable = false;
    if (AudioObjectIsPropertySettable(device, &address, &writable) || !writable) {
        return NO;
    }
    return AudioObjectSetPropertyData(device, &address, 0, NULL, sizeof(value), &value) == noErr;
}
static float volumeAcrossChannels(unsigned int device, BOOL writing, float replacement) {
    BOOL found = NO;
    float first = 0;
    BOOL wrote = NO;
    for (UInt32 element = 1; element <= 8; element++) {
        float value = 0;
        if (!scalarAt(device, kAudioDevicePropertyVolumeScalar, element, &value)) {
            if (found) {
                break;
            }
            continue;
        }
        if (!found) {
            first = value;
            found = YES;
        }
        if (writing && writeScalar(device, kAudioDevicePropertyVolumeScalar, element, replacement)) {
            wrote = YES;
        }
    }
    if (writing) {
        return wrote ? replacement : -1;
    }
    return found ? first : -1;
}
float FoniaVolume(unsigned int device) {
    float value = 0;
    if (scalarAt(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain, &value)) {
        return value;
    }
    if (scalarAt(device, kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain, &value)) {
        return value;
    }
    return volumeAcrossChannels(device, NO, 0);
}
BOOL FoniaSetVolume(unsigned int device, float value) {
    if (writeScalar(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain, value)) {
        return YES;
    }
    if (writeScalar(device, kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain, value)) {
        return YES;
    }
    return volumeAcrossChannels(device, YES, value) >= 0;
}
NSString *FoniaDeviceUID(unsigned int device) {
    return string(device, kAudioDevicePropertyDeviceUID) ?: @"";
}
unsigned int FoniaTransport(unsigned int device) {
    return number(device, kAudioDevicePropertyTransportType);
}
BOOL FoniaOwnAggregate(NSString *name) {
    return [name isEqualToString:@"Fonia • reprodução"];
}
BOOL FoniaOwnTap(NSString *name) {
    return [name isEqualToString:@"Fonia"];
}
static NSArray<NSNumber *> *objectIDs(AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress address = { selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &address, 0, NULL, &size) || !size) {
        return @[];
    }
    NSMutableData *storage = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, storage.mutableBytes)) {
        return @[];
    }
    NSMutableArray *result = [NSMutableArray array];
    const UInt32 *items = storage.bytes;
    for (UInt32 index = 0; index < size / sizeof(UInt32); index++) {
        [result addObject:@(items[index])];
    }
    return result;
}
static CATapDescription *tapDescription(AudioObjectID tap) {
    AudioObjectPropertyAddress address = { kAudioTapPropertyDescription, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    CFTypeRef raw = NULL;
    UInt32 size = sizeof(raw);
    if (AudioObjectGetPropertyData(tap, &address, 0, NULL, &size, &raw) || !raw) {
        return nil;
    }
    return (__bridge CATapDescription *)raw;
}
void FoniaRecover(void) {
    for (NSNumber *device in objectIDs(kAudioHardwarePropertyDevices)) {
        if (FoniaOwnAggregate(string(device.unsignedIntValue, kAudioObjectPropertyName))) {
            AudioHardwareDestroyAggregateDevice(device.unsignedIntValue);
        }
    }
    for (NSNumber *tap in objectIDs(kAudioHardwarePropertyTapList)) {
        CATapDescription *description = tapDescription(tap.unsignedIntValue);
        if (description && FoniaOwnTap(description.name)) {
            AudioHardwareDestroyProcessTap(tap.unsignedIntValue);
        }
    }
}
static void (^audioEvent)(void);
static _Atomic int refreshQueued;
static _Atomic int watchQueued;
static _Atomic BOOL observingAudio;
static NSMutableSet<NSNumber *> *watchedProcesses;
static void watchProcessesLocked(void);
static dispatch_queue_t audioWatchQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.github.lucaswilliameufrasio.fonia.audio-watch", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}
static OSStatus audioChanged(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses, void *context) {
    (void)object;
    (void)count;
    (void)addresses;
    (void)context;
    if (!atomic_load(&observingAudio)) {
        return noErr;
    }
    if (!atomic_exchange(&watchQueued, 1)) {
        dispatch_async(audioWatchQueue(), ^{
            atomic_store(&watchQueued, 0);
            if (!atomic_load(&observingAudio)) {
                return;
            }
            watchProcessesLocked();
        });
    }
    if (!audioEvent || atomic_exchange(&refreshQueued, 1)) {
        return noErr;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&refreshQueued, 0);
        if (!atomic_load(&observingAudio)) {
            return;
        }
        void (^handler)(void) = audioEvent;
        if (handler) {
            handler();
        }
    });
    return noErr;
}
static void observeProperty(AudioObjectID object, AudioObjectPropertySelector selector, BOOL adding) {
    AudioObjectPropertyAddress address = { selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    if (adding) {
        AudioObjectAddPropertyListener(object, &address, audioChanged, NULL);
    } else {
        AudioObjectRemovePropertyListener(object, &address, audioChanged, NULL);
    }
}
static void watchProcessesLocked(void) {
    if (!watchedProcesses) {
        watchedProcesses = [NSMutableSet set];
    }
    NSMutableSet<NSNumber *> *alive = [NSMutableSet set];
    for (NSNumber *process in FoniaProcesses()) {
        [alive addObject:process];
        if ([watchedProcesses containsObject:process]) {
            continue;
        }
        observeProperty(process.unsignedIntValue, kAudioProcessPropertyIsRunningOutput, YES);
        [watchedProcesses addObject:process];
    }
    NSArray<NSNumber *> *stale = [watchedProcesses allObjects];
    for (NSNumber *process in stale) {
        if ([alive containsObject:process]) {
            continue;
        }
        observeProperty(process.unsignedIntValue, kAudioProcessPropertyIsRunningOutput, NO);
        [watchedProcesses removeObject:process];
    }
}
void FoniaObserve(void (^handler)(void)) {
    dispatch_sync(audioWatchQueue(), ^{
        audioEvent = [handler copy];
        atomic_store(&observingAudio, YES);
        observeProperty(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, YES);
        observeProperty(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, YES);
        observeProperty(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultInputDevice, YES);
        observeProperty(kAudioObjectSystemObject, kAudioHardwarePropertyProcessObjectList, YES);
        watchProcessesLocked();
    });
}
void FoniaIgnore(void) {
    atomic_store(&observingAudio, NO);
    dispatch_sync(audioWatchQueue(), ^{
        observeProperty(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, NO);
        observeProperty(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, NO);
        observeProperty(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultInputDevice, NO);
        observeProperty(kAudioObjectSystemObject, kAudioHardwarePropertyProcessObjectList, NO);
        for (NSNumber *process in [watchedProcesses allObjects]) {
            observeProperty(process.unsignedIntValue, kAudioProcessPropertyIsRunningOutput, NO);
        }
        [watchedProcesses removeAllObjects];
        audioEvent = nil;
    });
}

// The aggregate's physical input streams precede the appended stereo tap.
// Only the tap feeds playback; never forward a device's microphone.
static OSStatus render(AudioDeviceID device, const AudioTimeStamp *now, const AudioBufferList *input,
                       const AudioTimeStamp *inTime, AudioBufferList *output, const AudioTimeStamp *outTime, void *context) {
    if (!input || !input->mNumberBuffers || !output) { return noErr; }
    const AudioBuffer *source = &input->mBuffers[input->mNumberBuffers - 1];
    if (!source->mData || source->mNumberChannels != 2) { return noErr; }
    const float *samples = source->mData;
    const float gain = atomic_load_explicit((_Atomic(float) *)context, memory_order_relaxed);
    UInt32 channel = 0;
    for (UInt32 i = 0; i < output->mNumberBuffers && channel < 2; i++) {
        AudioBuffer *target = &output->mBuffers[i];
        UInt32 width = target->mNumberChannels;
        if (!width) { continue; }
        UInt32 frames = MIN(source->mDataByteSize / (2 * sizeof(float)), target->mDataByteSize / (width * sizeof(float)));
        if (target->mData) {
            float *destination = target->mData;
            for (UInt32 frame = 0; frame < frames; frame++) {
                for (UInt32 c = 0; c < width && channel + c < 2; c++) {
                    destination[frame * width + c] = samples[frame * 2 + channel + c] * gain;
                }
            }
        }
        channel += width;
    }
    return noErr;
}
@implementation FoniaChannel {
    AudioObjectID _tap, _aggregate;
    AudioDeviceIOProcID _callback;
    _Atomic(float) _gain;
}
+ (instancetype)channel:(NSArray<NSNumber *> *)processes output:(unsigned int)device gain:(float)gain error:(NSError **)error {
    FoniaChannel *channel = [self new];
    OSStatus status = [channel start:processes output:device gain:gain];
    if (status) {
        [channel stop];
        if (error) { *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil]; }
        return nil;
    }
    return channel;
}
- (OSStatus)start:(NSArray<NSNumber *> *)processes output:(AudioDeviceID)device gain:(float)gain {
    NSString *uid = string(device, kAudioDevicePropertyDeviceUID);
    if (!uid || !processes.count) { return kAudioHardwareBadObjectError; }
    CATapDescription *description = [[CATapDescription alloc] initStereoMixdownOfProcesses:processes];
    description.privateTap = YES;
    description.muteBehavior = CATapMutedWhenTapped;
    description.name = @"Fonia";
    OSStatus status = AudioHardwareCreateProcessTap(description, &_tap);
    if (status) { return status; }
    AudioStreamBasicDescription format = {};
    status = readValue(_tap, kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal, &format, sizeof(format));
    if (status || format.mFormatID != kAudioFormatLinearPCM || !(format.mFormatFlags & kAudioFormatFlagIsFloat)
        || format.mChannelsPerFrame != 2 || format.mBytesPerFrame != 8 || format.mBitsPerChannel != 32) {
        return status ?: kAudioDeviceUnsupportedFormatError;
    }
    NSDictionary *configuration = @{
        @kAudioAggregateDeviceNameKey: @"Fonia • reprodução",
        @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceMainSubDeviceKey: uid,
        @kAudioAggregateDeviceSubDeviceListKey: @[@{@kAudioSubDeviceUIDKey: uid}],
        @kAudioAggregateDeviceTapListKey: @[@{@kAudioSubTapUIDKey: description.UUID.UUIDString,
                                               @kAudioSubTapDriftCompensationKey: @YES}]
    };
    status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)configuration, &_aggregate);
    if (status) { return status; }
    [self setLevel:gain];
    status = AudioDeviceCreateIOProcID(_aggregate, render, &_gain, &_callback);
    if (status) { return status; }
    return AudioDeviceStart(_aggregate, _callback);
}
- (void)setLevel:(float)value { atomic_store_explicit(&_gain, value, memory_order_relaxed); }
- (void)stop {
    if (_callback) {
        AudioDeviceStop(_aggregate, _callback);
        AudioDeviceDestroyIOProcID(_aggregate, _callback);
        _callback = NULL;
    }
    if (_aggregate) { AudioHardwareDestroyAggregateDevice(_aggregate); _aggregate = 0; }
    if (_tap) { AudioHardwareDestroyProcessTap(_tap); _tap = 0; }
}
- (void)dealloc { [self stop]; }
@end
