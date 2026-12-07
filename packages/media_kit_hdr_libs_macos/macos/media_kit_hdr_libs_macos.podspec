#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint media_kit_hdr_libs_macos.podspec` to validate before publishing.
#

# media_kit's stock libs package (media_kit_libs_macos_video, also pulled in
# by the media_kit_libs_video umbrella) vendors its own Mpv.xcframework. Two
# copies cannot coexist in one app, so refuse to install alongside it.
#
# Flutter writes .flutter-plugins-dependencies next to the app's pubspec and
# lists every plugin per platform. Under `pod install` that is one level above
# Pod::Config.instance.installation_root (the Podfile's directory). Commands
# that evaluate this podspec on its own (`pod ipc spec`, `pod lib lint`) run
# from the podspec's real directory instead, so the app is also found
# lexically from the plugin symlink Flutter evaluates it through:
# <app>/macos/Flutter/ephemeral/.symlinks/plugins/media_kit_hdr_libs_macos/macos
#
# With no such file, fall back to the symlinks themselves: podhelper.rb links
# every plugin under .symlinks/plugins/ before CocoaPods evaluates this
# podspec, and __dir__ keeps the symlink path. File.expand_path resolves `..`
# lexically, so it lands in .symlinks/plugins/ (File.join would let the kernel
# follow the symlink into the pub cache, where the stock package may well be
# present).
stock_libs = 'media_kit_libs_macos_video'
stock_libs_present = lambda do
  deps_files = []
  if defined?(Pod::Config)
    deps_files << File.expand_path('../.flutter-plugins-dependencies', Pod::Config.instance.installation_root.to_s)
  end
  if File.basename(File.expand_path('../../..', __dir__)) == '.symlinks'
    deps_files << File.expand_path('../../../../../../../.flutter-plugins-dependencies', __dir__)
  end
  deps_file = deps_files.find { |file| File.file?(file) }
  if deps_file
    require 'json'
    begin
      plugins = JSON.parse(File.read(deps_file)).fetch('plugins').fetch('macos')
      return plugins.any? { |plugin| plugin['name'] == stock_libs }
    rescue StandardError
      # Unreadable or unexpected shape: use the symlink check below.
    end
  end
  File.exist?(File.expand_path("../../#{stock_libs}", __dir__))
end

if stock_libs_present.call
  raise "media_kit_hdr_libs_macos and #{stock_libs} both ship libmpv; depend on only one (see the media_kit_hdr README)."
end

Pod::Spec.new do |s|
  # A failed download, checksum or extraction must stop `pod install` here,
  # not leave it to vendor frameworks that are not there.
  system("make") or raise "media_kit_hdr_libs_macos: make failed preparing the libmpv frameworks"

  s.name             = 'media_kit_hdr_libs_macos'
  s.version          = '0.1.0-dev'
  s.summary          = 'macOS libmpv with HDR output for package:media_kit_hdr'
  s.description      = <<-DESC
  macOS libmpv (the video-hdr build of libmpv-darwin-build) for package:media_kit and package:media_kit_hdr.
                       DESC
  s.homepage         = 'https://github.com/getmydia/media_kit_hdr'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'media_kit_hdr authors' => 'https://github.com/getmydia/media_kit_hdr' }

  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'FlutterMacOS'

  s.vendored_frameworks = 'Frameworks/*.xcframework'

  s.platform = :osx, '12.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version = '5.0'
end
