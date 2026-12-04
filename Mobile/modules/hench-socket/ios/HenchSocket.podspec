Pod::Spec.new do |s|
  s.name           = 'HenchSocket'
  s.version        = '1.0.0'
  s.summary        = 'WebSocket over TLS pinned to one certificate fingerprint, for Hench Link'
  s.description    = 'Opens a URLSessionWebSocketTask that trusts only the certificate whose SHA-256 matches.'
  s.author         = ''
  s.homepage       = 'https://docs.expo.dev/modules/'
  s.platforms      = {
    :ios => '16.4'
  }
  s.swift_version  = '5.9'
  s.source         = { git: '' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
  }

  s.source_files = "**/*.{h,m,mm,swift}"
end
