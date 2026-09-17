Pod::Spec.new do |s|
  s.name             = 'omron_plugin'
  s.version          = '0.0.1'
  s.summary          = 'Flutter bridge for OMRON BLE health devices'
  s.description      = 'Flutter bridge for OMRON BLE health devices.'
  s.homepage         = 'https://github.com/ynzy/omron_plugin'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'YNZY' => 'support@ynzykj.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'omron_plugin/Sources/omron_plugin/**/*'
  s.vendored_frameworks = 'Frameworks/OMRONLib.framework'
  s.resources        = [
    'Frameworks/OMRONLib.framework/CompanyNames.plist',
    'Frameworks/OMRONLib.framework/DefaultUserProfiles.plist',
    'Frameworks/OMRONLib.framework/FormatDescriptions.plist',
    'Frameworks/OMRONLib.framework/UUIDDescriptions.plist'
  ]
  s.dependency       'Flutter'
  s.platform         = :ios, '15.0'
  s.frameworks       = 'CoreBluetooth', 'Foundation', 'UIKit'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'OTHER_LDFLAGS' => '-ObjC',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386'
  }
  s.swift_version = '5.0'
end
