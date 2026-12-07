#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint media_kit_hdr.podspec` to validate before publishing.
#
# libmpv is not a dependency: MpvApi.swift resolves its symbols at runtime
# from the Mpv.framework that media_kit_hdr_libs_macos or
# media_kit_hdr_libs_ios embeds.
#
Pod::Spec.new do |s|
  s.name             = 'media_kit_hdr'
  s.version          = '0.1.0-dev'
  s.summary          = 'HDR video output for media_kit.'
  s.description      = <<-DESC
HDR video output for media_kit: mpv's gpu-next output in a platform view, with EDR.
                       DESC
  s.homepage         = 'https://github.com/getmydia/media_kit_hdr'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'media_kit_hdr authors' => 'https://github.com/getmydia/media_kit_hdr' }
  s.source           = { :path => '.' }
  s.source_files = 'media_kit_hdr/Sources/media_kit_hdr/**/*'

  # Set the deployment targets for both iOS and macOS.
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'

  # Define the platform-specific dependencies.
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'

  # Flutter.framework does not contain a i386 slice, which is specific to iOS.
  s.ios.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.osx.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }

  s.swift_version = '5.0'
end
