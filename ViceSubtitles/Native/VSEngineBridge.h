//
//  VSEngineBridge.h
//  ViceSubtitles
//
//  Objective-C++ 桥：把上游安卓项目 cuicui-V5/gtavi-radio-zh-android 的
//  C++ 指纹识别引擎（Native/Engine/，来源与授权见 Engine/NOTICE）暴露给
//  Swift。接口逐一对应上游 JNI 语义（engine_jni.cpp / NativeEngine.kt），
//  只是把 jlong 裸指针句柄换成 ObjC 对象、把 nativeStep 的 24 个 double
//  解析成结构化 VSStepSnapshot。chiaki（PS5 串流）一组接口一期不移植。
//
//  JNI -> 本桥对照：
//    nativeOpenIndex(path)                    -> +[VSFingerprintIndex openAtPath:error:]
//    nativeSetTrackDurations(handle, double[]) -> -[VSFingerprintIndex setTrackDurations:]
//    nativeCloseIndex(handle)                 -> 对象释放（dealloc）
//    nativeCreateSessionEx(handles, roles, rate, channels)
//                                             -> -[VSEngineSession initWithIndices:libRoles:inputSampleRate:channels:]
//    nativeDestroySession(handle)             -> 对象释放（dealloc）
//    nativeConfigure(...)                     -> -configureWithSilenceDb:minVotes:margin:micGain:broadcastCoastSeconds:
//    nativeConfigureAdvanced(...)             -> -configureAdvancedWithSensitivityMode:micPolicy:
//    nativeAttachNpcConversations(path)       -> -attachNpcConversationsAtPath:error:
//    nativeAttachPolicePack(...)              -> -attachPolicePackWithFpIndexPath:...（二期预留）
//    nativeSetPoliceEnabled(enabled)          -> -setPoliceEnabled:
//    nativeReset()                            -> -reset
//    nativePushInterleavedFloat(pcm, frames)  -> -pushInterleavedFloat:frames:
//    nativeStep(nowSec, out[24])              -> -stepAtTime: 返回 VSStepSnapshot
//    nativeDrainDebugReport()                 -> -drainDebugReport
//
//  线程模型（与上游一致，调用方必须遵守）：
//    - pushInterleavedFloat:frames: 单生产者：只能由同一个音频采集线程
//      调用（引擎内部是无锁 SPSC ring）。换音源/重启采集前必须先停掉
//      并确认旧采集线程不再调用 push，才能销毁或重建 session。
//    - stepAtTime: 只能由单个 worker 线程周期调用（上游节拍：警用开启
//      250ms、极限高敏 420ms、否则 500ms）。step 内部会再用引擎自己的
//      WorkerPool 并行匹配，调用线程也参与计算，可能耗时数十至上百毫秒，
//      不要在主线程或音频线程调用。
//    - configure / configureAdvanced / attach* / setPoliceEnabled / reset：
//      在 start 前（或 step 已停止时）调用，不要与 step 并发。
//    - 销毁顺序：先停采集（push）与 worker（step），再释放 session，
//      最后释放 index。session 内部持有 index 的 shared_ptr 副本，
//      index 对象先释放也不会悬空，但 durations 必须在建 session 前
//      设好（setTrackDurations 直接改 index 本体）。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 跟踪状态，对应 nativeStep out[0]（上游 TrackerState）。
typedef NS_ENUM(NSInteger, VSRecognitionState) {
    VSRecognitionStateSearching = 0, ///< 搜索中，无锁定
    VSRecognitionStateSwitching = 1, ///< 换轨确认中
    VSRecognitionStateLocked    = 2, ///< 已锁定某轨，posSec 可用
    VSRecognitionStateLost      = 3, ///< 曾锁定、现丢失（保留 anchor 待重验）
};

/// 库在双域跟踪中的角色，对应 nativeCreateSessionEx 的 libRoles。
typedef NS_ENUM(NSInteger, VSLibraryRole) {
    VSLibraryRoleBackground = 0, ///< radio / music（背景域，coast 长）
    VSLibraryRoleNPC        = 1, ///< npc 对话（前景域）
    VSLibraryRolePolice     = 2, ///< 警用对讲（前景域，二期）
};

/// 灵敏度，对应 nativeConfigureAdvanced 的 sensitivityMode（上游默认极限）。
typedef NS_ENUM(NSInteger, VSSensitivityMode) {
    VSSensitivityModeStandard = 0,
    VSSensitivityModeBalanced = 1,
    VSSensitivityModeExtreme  = 2,
};

/// 麦克风策略，对应 nativeConfigureAdvanced 的 micPolicy。
/// iPad 内置麦大概率只拿到 1-2 声道系统混音，多麦 DSP 基本只走 Ch0；
/// 默认自动即可，真机若出现伪立体声误判再试安全单麦。
typedef NS_ENUM(NSInteger, VSMicPolicy) {
    VSMicPolicyAutoAdaptive = 0,
    VSMicPolicyTopBack      = 1,
    VSMicPolicyBottom       = 2,
    VSMicPolicySafeMono     = 3,
};

extern NSString *const VSEngineErrorDomain;

#pragma mark - 指纹索引（fp_index.bin）

/// 一个库的指纹索引（GSFPIDX1，mmap 零拷贝只读）。
/// 对应 JNI 的 index 句柄（shared_ptr<FpIndex>）。
@interface VSFingerprintIndex : NSObject

/// 打开 fp_index.bin。失败返回 nil 并填 error（文件不存在、magic/版本
/// 不符、大小自洽校验失败等，原因来自引擎 out_error）。
+ (nullable instancetype)openAtPath:(NSString *)path error:(NSError **)error;

/// 设置各轨时长（秒），1-based：durations[n] 是第 n 轨时长，
/// durations[0] 占位不用，数组长度应为 maxTrackN + 1。
/// 必须在用此 index 建 session 之前调用。
- (void)setTrackDurations:(NSArray<NSNumber *> *)durations;

/// 索引头里的轨数 / frame_bits（诊断与自查用）。
@property (nonatomic, readonly) uint32_t trackCount;
@property (nonatomic, readonly) uint32_t frameBits;

- (instancetype)init NS_UNAVAILABLE;

@end

#pragma mark - step 快照（nativeStep 24 个 double 的结构化解析）

/// 一次 step 的结果。字段与上游 nativeStep out[24] 一一对应（下标见注释），
/// 另附 StepSnapshot 结构体里 JNI 未导出的字符串/背景域字段。
@interface VSStepSnapshot : NSObject

@property (nonatomic, readonly) VSRecognitionState state;   ///< out[0]
@property (nonatomic, readonly) uint32_t trackN;            ///< out[1] 1-based 轨号，0=无
@property (nonatomic, readonly) double posSec;              ///< out[2] 轨内位置（秒，窗口末端时刻）
@property (nonatomic, readonly) double confidence;          ///< out[3] 置信度（引擎定义，未归一化保证）
@property (nonatomic, readonly) NSInteger votes;            ///< out[4] 匹配票数
@property (nonatomic, readonly) double levelDb;             ///< out[5] 输入电平 dB
@property (nonatomic, readonly) double matchMs;             ///< out[6] 本步匹配耗时 ms
@property (nonatomic, readonly) NSInteger revision;         ///< out[7] 状态修订号（变化检测用）
@property (nonatomic, readonly) NSInteger libIndex;         ///< out[8] 命中库在 indices 数组中的下标
@property (nonatomic, readonly) NSInteger activeDomain;     ///< out[9] 0=背景(radio/music) 1=前景(npc/police)
@property (nonatomic, readonly) NSInteger matchStage;       ///< out[10] 0=Fast2.35 1=Long4.5 2=EQ4Band 3=MCRA 4=DenseCont 5=CtxScoped 6=CtxPred 7..10=警用
@property (nonatomic, readonly) NSInteger hitViewId;        ///< out[11] 命中音频视图
@property (nonatomic, readonly) NSInteger effectiveChannels;///< out[12]
@property (nonatomic, readonly) NSInteger physicalChannels; ///< out[13]
@property (nonatomic, readonly) BOOL fakeStereo;           ///< out[14]
@property (nonatomic, readonly) double tauSamples;          ///< out[15] 多麦时延（样本）
@property (nonatomic, readonly) double tauMs;               ///< out[16] 多麦时延 ms
@property (nonatomic, readonly) double coherence;           ///< out[17] 声道相干性
@property (nonatomic, readonly) double voiceSnrDb;          ///< out[18] 语音信噪比 dB
@property (nonatomic, readonly) double stepEmaMs;           ///< out[19] step 耗时 EMA ms
@property (nonatomic, readonly) NSInteger throttleLevel;    ///< out[20] 0=全速 1=中度 2=保守（热/CPU 节流）
@property (nonatomic, readonly) NSInteger workerThreads;    ///< out[21] 引擎内部 worker 线程数
@property (nonatomic, readonly) BOOL ctxActive;             ///< out[22] NPC 对话上下文是否活跃
@property (nonatomic, readonly) NSInteger ctxSlot;          ///< out[23] 上下文槽位

// 以下为 StepSnapshot 结构体字段，JNI 24-double 未导出，桥直接透传（诊断用）。
@property (nonatomic, readonly, copy) NSString *hitViewName;
@property (nonatomic, readonly, copy) NSString *ctxTopic;
@property (nonatomic, readonly) VSRecognitionState bgState; ///< 背景域状态（前景覆盖时仍可看电台进度）
@property (nonatomic, readonly) NSInteger bgLibIndex;
@property (nonatomic, readonly) uint32_t bgTrackN;
@property (nonatomic, readonly) double bgPosSec;
/// 0.1.25 候选投票诊断：本轮提名榜首/次高轨号、票数、候选数与领先幅度。
@property (nonatomic, readonly) uint32_t candTopTrackN;
@property (nonatomic, readonly) uint32_t candTopVotes;
@property (nonatomic, readonly) uint32_t candRunnerTrackN;
@property (nonatomic, readonly) uint32_t candRunnerVotes;
@property (nonatomic, readonly) uint32_t candCount;

- (instancetype)init NS_UNAVAILABLE;

@end

#pragma mark - 识别会话

/// 一次识别会话（对应 JNI session 句柄 RecognitionSession*）。
/// 引擎内部把输入重采样到 11025 Hz 单声道滑窗做指纹匹配；
/// 采集端喂任意采样率（8000-192000 clamp）x 1-4 声道交织 float 即可，
/// 本工程固定 22050 Hz 单声道（见 AudioCapture.targetSampleRate）。
@interface VSEngineSession : NSObject

/// indices 与 libRoles 一一对应（libRoles 元素为 VSLibraryRole 的 NSNumber；
/// 长度不符时缺省按 Background 处理，与 JNI 行为一致）。
/// inputSampleRate/channels 必须与之后 push 的 PCM 实际格式一致；
/// 格式变化时销毁重建 session，不要中途改。
- (instancetype)initWithIndices:(NSArray<VSFingerprintIndex *> *)indices
                       libRoles:(NSArray<NSNumber *> *)libRoles
               inputSampleRate:(NSInteger)inputSampleRate
                       channels:(NSInteger)channels;

/// 对应 nativeConfigure。上游实际调用固定 minVotes=9、margin=1.55、
/// broadcastCoastSeconds=12.0；silenceDb/micGain 上游默认 -70 / 2.5，
/// iOS 麦克风通路不同，需真机标定。
- (void)configureWithSilenceDb:(double)silenceDb
                      minVotes:(NSInteger)minVotes
                        margin:(double)margin
                       micGain:(double)micGain
        broadcastCoastSeconds:(double)broadcastCoastSeconds;

/// 对应 nativeConfigureAdvanced。
- (void)configureAdvancedWithSensitivityMode:(VSSensitivityMode)sensitivityMode
                                   micPolicy:(VSMicPolicy)micPolicy;

/// 挂 NPC 对话上下文（npc 包内的 conversations.bin，GSCNV1）。
/// 失败返回 NO 并填 error；上下文只是增强（CtxScoped/CtxPred 级联），
/// 挂载失败可降级继续识别。
- (BOOL)attachNpcConversationsAtPath:(NSString *)path error:(NSError **)error;

/// 二期预留：挂警用包。fpIndexPath 为警用 fp_index.bin，packDirectory
/// 内需有 dct.entries.bin/dct.packets.bin（及可选 spectral.* 模板），
/// durations 为 1-based 警用轨时长，policeLibIndex 为警用库在
/// indices 逻辑序列中的下标（上游 police 包不走 nativeOpenIndex，
/// 单独 attach）。一期不调用；接口先与 JNI 对齐备好。
- (BOOL)attachPolicePackWithFpIndexPath:(NSString *)fpIndexPath
                        packDirectory:(NSString *)packDirectory
                            durations:(NSArray<NSNumber *> *)durations
                     policeLibIndex:(NSInteger)policeLibIndex
                                error:(NSError **)error;

/// 二期预留：警用匹配开关（attach 成功后才有意义）。
- (void)setPoliceEnabled:(BOOL)enabled;

/// 清 DSP/tracker/denoiser 状态（对应 nativeReset），保留已加载索引与配置。
- (void)reset;

/// 喂交织 float PCM。frames 为帧数（每帧 channels 个样本），
/// 样本范围约 [-1, 1]。单生产者约束见文件头；非阻塞、实时安全
/// （写入引擎 SPSC ring，满则丢新数据）。
- (void)pushInterleavedFloat:(const float *)samples frames:(NSInteger)frames;

/// 推进一步识别。nowSec 为单调时钟秒（如 ProcessInfo.systemUptime）。
/// 单 worker 线程周期调用，节拍见文件头。
- (VSStepSnapshot *)stepAtTime:(double)nowSec;

/// 排空引擎诊断日志文本（对应 nativeDrainDebugReport），调试页展示用。
- (NSString *)drainDebugReport;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
