from pathlib import Path
import hashlib
root=Path(__file__).resolve().parent.parent/"ios"
proj=root/"NovaAI.xcodeproj";proj.mkdir(exist_ok=True)
def ident(s):return hashlib.sha1(s.encode()).hexdigest()[:24].upper()
objects=[]
def obj(n,text):
    i=ident(n);objects.append(f"    {i} /* {n} */ = {{ {text} }};");return i
def refs(items):return "( "+", ".join(items)+", )" if items else "()"
src=[];build=[];testsrc=[];testbuild=[]
for folder,files,bs in (("NovaAI",src,build),("NovaAITests",testsrc,testbuild)):
    for path in sorted((root/folder).glob("*.swift")):
        f=obj(folder+"/"+path.name,f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{path.name}"; sourceTree = "<group>";')
        files.append(f);bs.append(obj(path.name+" build",f"isa = PBXBuildFile; fileRef = {f};"))
assets=obj("NovaAI/Assets.xcassets",'isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = "<group>";')
src.append(assets)
asset_build=obj("Assets.xcassets build",f"isa = PBXBuildFile; fileRef = {assets};")
app_product=obj("NovaAI.app",'isa = PBXFileReference; explicitFileType = wrapper.application; path = NovaAI.app; sourceTree = BUILT_PRODUCTS_DIR;')
test_product=obj("NovaAITests.xctest",'isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = NovaAITests.xctest; sourceTree = BUILT_PRODUCTS_DIR;')
app_group=obj("App group",f'isa = PBXGroup; children = {refs(src)}; path = NovaAI; sourceTree = "<group>";')
test_group=obj("Tests group",f'isa = PBXGroup; children = {refs(testsrc)}; path = NovaAITests; sourceTree = "<group>";')
products=obj("Products",f'isa = PBXGroup; children = {refs([app_product,test_product])}; name = Products; sourceTree = "<group>";')
main=obj("Root group",f'isa = PBXGroup; children = {refs([app_group,test_group,products])}; sourceTree = "<group>";')
def phase(name,rows,kind):
    return obj(name,f"isa = {kind}; buildActionMask = 2147483647; files = {refs(rows)}; runOnlyForDeploymentPostprocessing = 0;")
def configs(name,settings):
    rows=[]
    for mode in ("Debug","Release"):
        extra="SWIFT_OPTIMIZATION_LEVEL = \"-Onone\"; ENABLE_TESTABILITY = YES;" if mode=="Debug" else 'SWIFT_COMPILATION_MODE = wholemodule;'
        rows.append(obj(name+" "+mode,f"isa = XCBuildConfiguration; buildSettings = {{ {settings} {extra} }}; name = {mode};"))
    return obj(name+" configurations",f"isa = XCConfigurationList; buildConfigurations = {refs(rows)}; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;")
shared='IPHONEOS_DEPLOYMENT_TARGET = 27.0; SDKROOT = iphoneos; SWIFT_VERSION = 5.0; TARGETED_DEVICE_FAMILY = 1; CLANG_ENABLE_MODULES = YES;'
appconf=configs("App",shared+' ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_CFBundleDisplayName = "Nova AI"; INFOPLIST_KEY_NSCameraUsageDescription = "Scan Nova AI pairing QR code"; INFOPLIST_KEY_NSFaceIDUsageDescription = "Protect local AI conversations"; INFOPLIST_KEY_NSLocalNetworkUsageDescription = "Connect to your Nova AI Host"; INFOPLIST_KEY_UILaunchScreen_Generation = YES; PRODUCT_BUNDLE_IDENTIFIER = com.novaai.mobile; PRODUCT_NAME = "$(TARGET_NAME)"; MARKETING_VERSION = 0.1.0; CURRENT_PROJECT_VERSION = 1; CODE_SIGN_STYLE = Automatic; APS_ENVIRONMENT = development;')
testconf=configs("Tests",shared+' GENERATE_INFOPLIST_FILE = YES; PRODUCT_BUNDLE_IDENTIFIER = com.novaai.mobile.tests; PRODUCT_NAME = "$(TARGET_NAME)"; TEST_HOST = "$(BUILT_PRODUCTS_DIR)/NovaAI.app/NovaAI"; BUNDLE_LOADER = "$(TEST_HOST)";')
projectconf=configs("Project",shared)
app_phases=[phase("App sources",build,"PBXSourcesBuildPhase"),phase("App frameworks",[],"PBXFrameworksBuildPhase"),phase("App resources",[asset_build],"PBXResourcesBuildPhase")]
test_phases=[phase("Tests sources",testbuild,"PBXSourcesBuildPhase"),phase("Tests frameworks",[],"PBXFrameworksBuildPhase"),phase("Tests resources",[],"PBXResourcesBuildPhase")]
app=obj("NovaAI",f'isa = PBXNativeTarget; buildConfigurationList = {appconf}; buildPhases = {refs(app_phases)}; buildRules = (); dependencies = (); name = NovaAI; productName = NovaAI; productReference = {app_product}; productType = "com.apple.product-type.application";')
proxy=obj("App proxy",f'isa = PBXContainerItemProxy; containerPortal = {ident("Project")}; proxyType = 1; remoteGlobalIDString = {app}; remoteInfo = NovaAI;')
dep=obj("Test dependency",f"isa = PBXTargetDependency; target = {app}; targetProxy = {proxy};")
test=obj("NovaAITests",f'isa = PBXNativeTarget; buildConfigurationList = {testconf}; buildPhases = {refs(test_phases)}; buildRules = (); dependencies = {refs([dep])}; name = NovaAITests; productName = NovaAITests; productReference = {test_product}; productType = "com.apple.product-type.bundle.unit-test";')
pid=obj("Project",f'isa = PBXProject; attributes = {{ LastUpgradeCheck = 1600; TargetAttributes = {{ {test} = {{ TestTargetID = {app}; }}; }}; }}; buildConfigurationList = {projectconf}; compatibilityVersion = "Xcode 14.0"; developmentRegion = ru; knownRegions = (ru,en,Base); mainGroup = {main}; productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = {refs([app,test])};')
(proj/"project.pbxproj").write_text("// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n"+"\n".join(objects)+f"\n}}; rootObject = {pid};\n}}\n",encoding="utf-8")
schemes=proj/"xcshareddata"/"xcschemes";schemes.mkdir(parents=True,exist_ok=True)
def br(i,n,product):return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{i}" BuildableName="{product}" BlueprintName="{n}" ReferencedContainer="container:NovaAI.xcodeproj"/>'
(schemes/"NovaAI.xcscheme").write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{br(app,"NovaAI","NovaAI.app")}</BuildActionEntry></BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO">{br(test,"NovaAITests","NovaAITests.xctest")}</TestableReference></Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{br(app,"NovaAI","NovaAI.app")}</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES"/><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>''',encoding="utf-8")
