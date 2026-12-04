Pod::Spec.new do |s|
  s.name           = 'HenchDevice'
  s.version        = '1.0.0'
  s.summary        = 'What Hench can do on the iPhone: timers and alarms, the location, opening links'
  s.description    = 'AlarmKit timers and alarms (iOS 26), one Core Location fix with its place name, and UIApplication.open.'
  s.author         = ''
  s.homepage       = 'https://docs.expo.dev/modules/'
  s.platforms      = {
    :ios => '17.0'
  }
  s.swift_version  = '5.9'
  s.source         = { git: '' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'
  s.frameworks = 'CoreLocation', 'SwiftUI', 'ActivityKit'
  # AlarmKit is iOS 26 only: weakly linked, so the app still opens on iOS 17.
  s.weak_frameworks = 'AlarmKit'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
  }

  s.source_files = "**/*.{h,m,mm,swift}"
end
