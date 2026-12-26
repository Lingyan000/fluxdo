// 原生构建和宿主检查共用相同的库名与目标路径。
const mobileCoreName = 'fluxdo_core';
const androidCoreFile = 'lib$mobileCoreName.so';
const iosCoreFile = 'lib$mobileCoreName.a';

String androidCoreOutput(String abi) =>
    'android/app/src/main/jniLibs/$abi/$androidCoreFile';

const iosCoreOutputs = {
  'aarch64-apple-ios': 'ios/rust_libs/device/$iosCoreFile',
  'aarch64-apple-ios-sim': 'ios/rust_libs/simulator/$iosCoreFile',
};
