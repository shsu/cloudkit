#!/usr/bin/env ruby
# Writes CloudVault.xcodeproj. Run it after you add or move a Swift file.
gem 'xcodeproj', '1.28.1'
require 'xcodeproj'

Dir.chdir(File.expand_path('..', __dir__))
path = File.expand_path('CloudVault.xcodeproj')
p = Xcodeproj::Project.new(path, false, 77)
t = p.new_target(:application, 'CloudVault', :ios, '27.0')
t.frameworks_build_phase.clear
p.frameworks_group.recursive_children.reverse_each(&:remove_from_project) # a Foundation reference that nothing uses
p.frameworks_group.remove_from_project
cfg = p.new_file('Config.xcconfig')
app = p.new_group('App', 'App')
core = p.new_group('Core', 'Core/Sources/Core')
# Xcode compiles a filtered file only for the platforms it names. The filter 'ios' includes the simulator.
{ 'Shared' => nil, 'Mac' => %w[macos], 'iPhone' => %w[ios] }.each do |folder, platforms|
  group = app.new_group(folder, folder)
  Dir["App/#{folder}/*.swift"].sort.each do |f|
    t.add_file_references([group.new_file(File.basename(f))]) { |build_file| build_file.platform_filters = platforms if platforms }
  end
end
%w[iOS.entitlements macOS.entitlements].each { |f| app.new_file(f) }
Dir['Core/Sources/Core/*.swift'].sort.each { |f| t.add_file_references([core.new_file(File.basename(f))]) }
t.build_configurations.each do |c|
  c.base_configuration_reference = cfg
  c.build_settings = {
    'PRODUCT_NAME' => '$(TARGET_NAME)', 'PRODUCT_BUNDLE_IDENTIFIER' => '$(VAULT_BUNDLE_ID)',
    'MARKETING_VERSION' => '1.0', 'CURRENT_PROJECT_VERSION' => '1', 'CODE_SIGN_STYLE' => 'Automatic',
    'CODE_SIGN_ENTITLEMENTS' => 'App/iOS.entitlements', 'CODE_SIGN_ENTITLEMENTS[sdk=macosx*]' => 'App/macOS.entitlements',
    'SDKROOT' => 'auto', 'SUPPORTED_PLATFORMS' => 'iphoneos iphonesimulator macosx', 'TARGETED_DEVICE_FAMILY' => '1,2',
    'SUPPORTS_MACCATALYST' => 'NO', 'SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD' => 'NO',
    'IPHONEOS_DEPLOYMENT_TARGET' => '27.0', 'MACOSX_DEPLOYMENT_TARGET' => '27.0',
    'SWIFT_VERSION' => '6.0', 'SWIFT_DEFAULT_ACTOR_ISOLATION' => 'MainActor', 'SWIFT_TREAT_WARNINGS_AS_ERRORS' => 'YES', 'ENABLE_HARDENED_RUNTIME' => 'YES',
    'GENERATE_INFOPLIST_FILE' => 'YES', 'INFOPLIST_KEY_NSFaceIDUsageDescription' => 'Opens your vault.',
    'INFOPLIST_KEY_UILaunchScreen_Generation' => 'YES', 'INFOPLIST_KEY_UIApplicationSceneManifest_Generation' => 'YES',
    'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone' => 'UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight',
    'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad' => 'UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight',
    'LD_RUNPATH_SEARCH_PATHS' => '$(inherited) @executable_path/Frameworks', 'LD_RUNPATH_SEARCH_PATHS[sdk=macosx*]' => '$(inherited) @executable_path/../Frameworks',
  }
end
p.build_configurations.each { |c| %w[IPHONEOS_DEPLOYMENT_TARGET SDKROOT].each { |k| c.build_settings.delete(k) } }
p.predictabilize_uuids # the same files always give the same project
p.save

# Last, because the scheme refers to the target by its final ID.
scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(t, nil, launch_target: true)
scheme.save_as(path, 'CloudVault')
