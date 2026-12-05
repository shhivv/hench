Pod::Spec.new do |s|
  s.name           = 'HenchCloud'
  s.version        = '1.0.0'
  s.summary        = 'Hench Cloud: the iPhone and the Mac through the person’s private iCloud database'
  s.description    = 'A CKSyncEngine on the private database (in Hench’s zone), its local copy, and Hench’s notifications.'
  s.author         = ''
  s.homepage       = 'https://docs.expo.dev/modules/'
  s.platforms      = {
    :ios => '17.0'
  }
  s.swift_version  = '5.9'
  s.source         = { git: '' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'
  s.frameworks = 'CloudKit', 'UserNotifications', 'ActivityKit'
  s.libraries = 'sqlite3'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
  }

  s.source_files = "**/*.{h,m,mm,swift}"
end
