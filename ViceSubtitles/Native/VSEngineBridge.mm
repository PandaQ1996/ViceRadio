//
//  VSEngineBridge.mm
//  ViceSubtitles
//
//  ObjC++ 桥实现：语义对齐上游 engine_jni.cpp（见 VSEngineBridge.h 对照表），
//  C++ 异常在此层全部捕获转成 NSError / nil / SEARCHING 快照，绝不穿透到
//  Swift。引擎源码在 Engine/ 目录（来源与授权见 Engine/NOTICE）。
//

#import "VSEngineBridge.h"

#include "Engine/fp_index.hpp"
#include "Engine/recognition_session.hpp"

#include <exception>
#include <memory>
#include <string>
#include <vector>

NSString *const VSEngineErrorDomain = @"VSEngineErrorDomain";

namespace {

NSError *VSMakeError(NSString *message) {
    return [NSError errorWithDomain:VSEngineErrorDomain
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"未知引擎错误"}];
}

std::vector<double> VSDoublesFromNumbers(NSArray<NSNumber *> *numbers) {
    std::vector<double> values;
    values.reserve(numbers.count);
    for (NSNumber *number in numbers) {
        values.push_back(number.doubleValue);
    }
    return values;
}

} // namespace

#pragma mark - VSFingerprintIndex

@interface VSFingerprintIndex ()
- (std::shared_ptr<gamesub::FpIndex>)cppIndex;
@end

@implementation VSFingerprintIndex {
    std::shared_ptr<gamesub::FpIndex> _index;
}

+ (instancetype)openAtPath:(NSString *)path error:(NSError **)error {
    try {
        auto index = std::make_shared<gamesub::FpIndex>();
        std::string err;
        if (!index->open(path.UTF8String ?: "", err)) {
            if (error) {
                *error = VSMakeError([NSString stringWithFormat:@"打开指纹索引失败（%@）：%@",
                                      path.lastPathComponent,
                                      [NSString stringWithUTF8String:err.c_str()] ?: @"未知原因"]);
            }
            return nil;
        }
        VSFingerprintIndex *result = [[VSFingerprintIndex alloc] initInternal];
        result->_index = std::move(index);
        return result;
    } catch (const std::exception &e) {
        if (error) {
            *error = VSMakeError([NSString stringWithFormat:@"打开指纹索引异常：%s", e.what()]);
        }
        return nil;
    } catch (...) {
        if (error) {
            *error = VSMakeError(@"打开指纹索引异常（未知）");
        }
        return nil;
    }
}

// 头文件 init 已标 NS_UNAVAILABLE，内部构造走这个入口。
- (instancetype)initInternal {
    return [super init];
}

- (std::shared_ptr<gamesub::FpIndex>)cppIndex {
    return _index;
}

- (void)setTrackDurations:(NSArray<NSNumber *> *)durations {
    if (!_index) return;
    try {
        _index->set_track_durations(VSDoublesFromNumbers(durations));
    } catch (...) {
        // 与 JNI 一致：durations 设置失败不抛错（最坏是时长钳制失效）。
    }
}

- (uint32_t)trackCount {
    return _index ? _index->track_count() : 0;
}

- (uint32_t)frameBits {
    return _index ? _index->frame_bits() : 0;
}

@end

#pragma mark - VSStepSnapshot

@interface VSStepSnapshot ()
@property (nonatomic, readwrite) VSRecognitionState state;
@property (nonatomic, readwrite) uint32_t trackN;
@property (nonatomic, readwrite) double posSec;
@property (nonatomic, readwrite) double confidence;
@property (nonatomic, readwrite) NSInteger votes;
@property (nonatomic, readwrite) double levelDb;
@property (nonatomic, readwrite) double matchMs;
@property (nonatomic, readwrite) NSInteger revision;
@property (nonatomic, readwrite) NSInteger libIndex;
@property (nonatomic, readwrite) NSInteger activeDomain;
@property (nonatomic, readwrite) NSInteger matchStage;
@property (nonatomic, readwrite) NSInteger hitViewId;
@property (nonatomic, readwrite) NSInteger effectiveChannels;
@property (nonatomic, readwrite) NSInteger physicalChannels;
@property (nonatomic, readwrite) BOOL fakeStereo;
@property (nonatomic, readwrite) double tauSamples;
@property (nonatomic, readwrite) double tauMs;
@property (nonatomic, readwrite) double coherence;
@property (nonatomic, readwrite) double voiceSnrDb;
@property (nonatomic, readwrite) double stepEmaMs;
@property (nonatomic, readwrite) NSInteger throttleLevel;
@property (nonatomic, readwrite) NSInteger workerThreads;
@property (nonatomic, readwrite) BOOL ctxActive;
@property (nonatomic, readwrite) NSInteger ctxSlot;
@property (nonatomic, readwrite, copy) NSString *hitViewName;
@property (nonatomic, readwrite, copy) NSString *ctxTopic;
@property (nonatomic, readwrite) VSRecognitionState bgState;
@property (nonatomic, readwrite) NSInteger bgLibIndex;
@property (nonatomic, readwrite) uint32_t bgTrackN;
@property (nonatomic, readwrite) double bgPosSec;
@property (nonatomic, readwrite) uint32_t candTopTrackN;
@property (nonatomic, readwrite) uint32_t candTopVotes;
@property (nonatomic, readwrite) uint32_t candRunnerTrackN;
@property (nonatomic, readwrite) uint32_t candRunnerVotes;
@property (nonatomic, readwrite) uint32_t candCount;
@end

@implementation VSStepSnapshot

- (instancetype)initInternal {
    self = [super init];
    if (self) {
        _state = VSRecognitionStateSearching;
        _levelDb = -100.0;
        _hitViewName = @"";
        _ctxTopic = @"";
        _bgState = VSRecognitionStateSearching;
    }
    return self;
}

@end

#pragma mark - VSEngineSession

@implementation VSEngineSession {
    std::unique_ptr<gamesub::RecognitionSession> _session;
}

- (instancetype)initWithIndices:(NSArray<VSFingerprintIndex *> *)indices
                       libRoles:(NSArray<NSNumber *> *)libRoles
               inputSampleRate:(NSInteger)inputSampleRate
                       channels:(NSInteger)channels {
    self = [super init];
    if (!self) return nil;
    try {
        std::vector<std::shared_ptr<gamesub::FpIndex>> cppIndices;
        std::vector<int> roles;
        cppIndices.reserve(indices.count);
        roles.reserve(indices.count);
        for (NSUInteger i = 0; i < indices.count; i++) {
            auto cppIndex = [indices[i] cppIndex];
            if (!cppIndex) continue;
            cppIndices.push_back(cppIndex);
            // 与 JNI 一致：roles 长度不符时缺省 0（Background）。
            const int role = (libRoles.count == indices.count)
                                 ? libRoles[i].intValue
                                 : static_cast<int>(VSLibraryRoleBackground);
            roles.push_back(role);
        }
        _session = std::make_unique<gamesub::RecognitionSession>(
            std::move(cppIndices),
            static_cast<int>(inputSampleRate),
            static_cast<int>(channels),
            std::move(roles));
    } catch (...) {
        // 构造失败时 _session 为空，后续调用全部安全降级为无操作/SEARCHING；
        // Swift 侧 prepare 后应 step 一次或查 drainDebugReport 确认。
        _session.reset();
    }
    return self;
}

- (void)configureWithSilenceDb:(double)silenceDb
                      minVotes:(NSInteger)minVotes
                        margin:(double)margin
                       micGain:(double)micGain
        broadcastCoastSeconds:(double)broadcastCoastSeconds {
    if (!_session) return;
    try {
        _session->configure(silenceDb,
                            static_cast<int>(minVotes),
                            margin,
                            micGain,
                            broadcastCoastSeconds);
    } catch (...) {
    }
}

- (void)configureAdvancedWithSensitivityMode:(VSSensitivityMode)sensitivityMode
                                   micPolicy:(VSMicPolicy)micPolicy {
    if (!_session) return;
    try {
        _session->configure_advanced(static_cast<int>(sensitivityMode),
                                     static_cast<int>(micPolicy));
    } catch (...) {
    }
}

- (BOOL)attachNpcConversationsAtPath:(NSString *)path error:(NSError **)error {
    if (!_session) {
        if (error) *error = VSMakeError(@"引擎会话未创建，无法挂 NPC 对话上下文。");
        return NO;
    }
    try {
        std::string err;
        const bool ok = _session->attach_npc_conversations(path.UTF8String ?: "", err);
        if (!ok && error) {
            *error = VSMakeError([NSString stringWithFormat:@"挂 NPC 对话上下文失败：%@",
                                  [NSString stringWithUTF8String:err.c_str()] ?: @"未知原因"]);
        }
        return ok ? YES : NO;
    } catch (const std::exception &e) {
        if (error) *error = VSMakeError([NSString stringWithFormat:@"挂 NPC 对话上下文异常：%s", e.what()]);
        return NO;
    } catch (...) {
        if (error) *error = VSMakeError(@"挂 NPC 对话上下文异常（未知）");
        return NO;
    }
}

- (BOOL)attachPolicePackWithFpIndexPath:(NSString *)fpIndexPath
                        packDirectory:(NSString *)packDirectory
                            durations:(NSArray<NSNumber *> *)durations
                     policeLibIndex:(NSInteger)policeLibIndex
                                error:(NSError **)error {
    if (!_session) {
        if (error) *error = VSMakeError(@"引擎会话未创建，无法挂警用包。");
        return NO;
    }
    try {
        std::string err;
        const bool ok = _session->attach_police(fpIndexPath.UTF8String ?: "",
                                                packDirectory.UTF8String ?: "",
                                                VSDoublesFromNumbers(durations),
                                                static_cast<uint32_t>(policeLibIndex),
                                                err);
        if (!ok && error) {
            *error = VSMakeError([NSString stringWithFormat:@"挂警用包失败：%@",
                                  [NSString stringWithUTF8String:err.c_str()] ?: @"未知原因"]);
        }
        return ok ? YES : NO;
    } catch (const std::exception &e) {
        if (error) *error = VSMakeError([NSString stringWithFormat:@"挂警用包异常：%s", e.what()]);
        return NO;
    } catch (...) {
        if (error) *error = VSMakeError(@"挂警用包异常（未知）");
        return NO;
    }
}

- (void)setPoliceEnabled:(BOOL)enabled {
    if (!_session) return;
    _session->set_police_enabled(enabled == YES);
}

- (void)reset {
    if (!_session) return;
    try {
        _session->reset();
    } catch (...) {
    }
}

- (void)pushInterleavedFloat:(const float *)samples frames:(NSInteger)frames {
    if (!_session || !samples || frames <= 0) return;
    try {
        _session->push_interleaved_float(samples, static_cast<size_t>(frames));
    } catch (...) {
        // 音频线程绝不抛错；丢一帧远好于崩溃。
    }
}

- (VSStepSnapshot *)stepAtTime:(double)nowSec {
    VSStepSnapshot *snapshot = [[VSStepSnapshot alloc] initInternal];
    if (!_session) return snapshot;
    try {
        const gamesub::StepSnapshot snap = _session->step(nowSec);
        // 与上游 nativeStep 完全一致地先组 24 个 double，再逐项解析，
        // 保证字段语义与安卓端逐下标对齐（见头文件下标注释）。
        const double out[24] = {
            static_cast<double>(snap.state),               // 0
            static_cast<double>(snap.track_n),             // 1
            snap.pos_sec,                                  // 2
            snap.confidence,                               // 3
            static_cast<double>(snap.votes),               // 4
            snap.level_db,                                 // 5
            snap.match_ms,                                 // 6
            static_cast<double>(snap.revision),            // 7
            static_cast<double>(snap.lib_index),           // 8
            static_cast<double>(snap.active_domain),       // 9
            static_cast<double>(snap.match_stage),         // 10
            static_cast<double>(snap.hit_view_id),         // 11
            static_cast<double>(snap.effective_channels),  // 12
            static_cast<double>(snap.physical_channels),   // 13
            snap.fake_stereo ? 1.0 : 0.0,                  // 14
            snap.tau_samples,                              // 15
            snap.tau_ms,                                   // 16
            snap.coherence,                                // 17
            snap.voice_snr_db,                             // 18
            snap.step_ema_ms,                              // 19
            static_cast<double>(snap.throttle_level),      // 20
            static_cast<double>(snap.worker_threads),      // 21
            snap.ctx_active ? 1.0 : 0.0,                   // 22
            static_cast<double>(snap.ctx_slot)             // 23
        };
        snapshot.state = static_cast<VSRecognitionState>(static_cast<NSInteger>(out[0]));
        snapshot.trackN = static_cast<uint32_t>(out[1]);
        snapshot.posSec = out[2];
        snapshot.confidence = out[3];
        snapshot.votes = static_cast<NSInteger>(out[4]);
        snapshot.levelDb = out[5];
        snapshot.matchMs = out[6];
        snapshot.revision = static_cast<NSInteger>(out[7]);
        snapshot.libIndex = static_cast<NSInteger>(out[8]);
        snapshot.activeDomain = static_cast<NSInteger>(out[9]);
        snapshot.matchStage = static_cast<NSInteger>(out[10]);
        snapshot.hitViewId = static_cast<NSInteger>(out[11]);
        snapshot.effectiveChannels = static_cast<NSInteger>(out[12]);
        snapshot.physicalChannels = static_cast<NSInteger>(out[13]);
        snapshot.fakeStereo = out[14] != 0.0;
        snapshot.tauSamples = out[15];
        snapshot.tauMs = out[16];
        snapshot.coherence = out[17];
        snapshot.voiceSnrDb = out[18];
        snapshot.stepEmaMs = out[19];
        snapshot.throttleLevel = static_cast<NSInteger>(out[20]);
        snapshot.workerThreads = static_cast<NSInteger>(out[21]);
        snapshot.ctxActive = out[22] != 0.0;
        snapshot.ctxSlot = static_cast<NSInteger>(out[23]);
        // JNI 未导出的结构体字段直接透传（诊断用）。
        snapshot.hitViewName = [NSString stringWithUTF8String:snap.hit_view_name.c_str()] ?: @"";
        snapshot.ctxTopic = [NSString stringWithUTF8String:snap.ctx_topic.c_str()] ?: @"";
        snapshot.bgState = static_cast<VSRecognitionState>(snap.bg_state);
        snapshot.bgLibIndex = static_cast<NSInteger>(snap.bg_lib_index);
        snapshot.bgTrackN = snap.bg_track_n;
        snapshot.bgPosSec = snap.bg_pos_sec;
        snapshot.candTopTrackN = snap.cand_top_track_n;
        snapshot.candTopVotes = snap.cand_top_votes;
        snapshot.candRunnerTrackN = snap.cand_runner_track_n;
        snapshot.candRunnerVotes = snap.cand_runner_votes;
        snapshot.candCount = snap.cand_count;
    } catch (...) {
        // 返回 SEARCHING 空快照，worker 下一节拍继续。
    }
    return snapshot;
}

- (NSString *)drainDebugReport {
    if (!_session) return @"";
    try {
        const std::string report = _session->drain_debug_report();
        return [NSString stringWithUTF8String:report.c_str()] ?: @"";
    } catch (...) {
        return @"";
    }
}

@end
