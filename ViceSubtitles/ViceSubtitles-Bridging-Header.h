//
//  ViceSubtitles-Bridging-Header.h
//  Swift -> ObjC++ 桥（C++ 指纹引擎）的唯一入口。
//  project.yml 中 SWIFT_OBJC_BRIDGING_HEADER 指向本文件。
//  注意：本文件会被 Swift 编译器按 C/ObjC 解析，绝不能 include 任何
//  C++ 头文件（Engine/*.hpp 只允许在 .mm 里 include）。
//

#import "Native/VSEngineBridge.h"
