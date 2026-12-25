Pod::Spec.new do |s|
  s.name = 'fluxdo_webview'
  s.version = '0.1.0'
  s.summary = 'FluxDO 的系统网页视图、后台会话与浏览器存储。'
  s.homepage = 'https://github.com/Lingyan000/fluxdo'
  s.license = { :type => 'Apache-2.0', :file => '../LICENSE' }
  s.author = 'FluxDO'
  s.source = { :path => '.' }
  s.source_files = 'fluxdo_webview/Sources/fluxdo_webview/**/*.swift'
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'
  s.frameworks = 'WebKit', 'Network', 'Security'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version = '5.9'
end
