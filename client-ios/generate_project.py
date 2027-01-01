#!/usr/bin/env python3
"""生成含本地 NBTunnel 包的 NBIME.xcodeproj，主应用与键盘扩展共享桌面端核心源码。"""
import os
import shutil

ROOT = os.path.dirname(os.path.abspath(__file__))
PROJ_DIR = os.path.join(ROOT, "NBIME.xcodeproj")
os.makedirs(PROJ_DIR, exist_ok=True)

# iOS AppIcon 使用专版 1024x1024 满画幅图标（避免 macOS 图标自带留白造成框套框）
dst_icon = os.path.join(ROOT, "App", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png")
if not os.path.exists(dst_icon):
    src_icon = os.path.abspath(os.path.join(ROOT, "..", "design", "app-icon", "NB-Wave-iOS.png"))
    if not os.path.isfile(src_icon):
        raise FileNotFoundError(f"缺少 iOS 图标 {dst_icon}，也找不到原稿 {src_icon}")
    os.makedirs(os.path.dirname(dst_icon), exist_ok=True)
    shutil.copy2(src_icon, dst_icon)

TEAM_ID = "Y4SL9Z98Q9"
APP_BUNDLE_ID = "io.clawling.nbime"
KB_BUNDLE_ID = "io.clawling.nbime.keyboard"

# 直接共享的桌面端纯 Foundation 核心护栏文件（单一数据源，零复制）
DESKTOP_CORE_FILES = [
    "AdaptiveTail.swift",
    "DeterminerRestart.swift",
    "SentenceRestart.swift",
    "Signfix.swift",
    "Spelling.swift",
    "Hotfix.swift",
    "HotwordEcho.swift",
    "HotwordLexicon.swift",
    "Replace.swift",
    "PolishFidelity.swift",
    "VoiceEditCommand.swift",
]

core_file_refs = []
core_app_build_files = []
core_kb_build_files = []
core_group_children = []
core_app_sources = []
core_kb_sources = []

# 对话涉及本机历史与 SwiftUI，只编进主应用，不引入键盘扩展。
CHAT_FILES = ["NBChatTypes.swift", "NBChatStore.swift", "NBChatProtocol.swift", "NBChatModel.swift", "NBChatView.swift"]
for idx, name in enumerate(DESKTOP_CORE_FILES + CHAT_FILES + ["AudioPreprocess.swift"], start=1):
    fid = f"F003{idx:04d}0000000000000001"
    bid_app = f"B003{idx:04d}0000000000000001"
    bid_kb = f"B004{idx:04d}0000000000000001"
    core_file_refs.append(
        f'\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = {name}; path = "../client-mac/Sources/{name}"; sourceTree = "<group>"; }};'
    )
    core_app_build_files.append(
        f'\t\t{bid_app} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fid} /* {name} */; }};'
    )
    core_group_children.append(f'\t\t\t\t{fid} /* {name} */,')
    core_app_sources.append(f'\t\t\t\t{bid_app} /* {name} in Sources */,')
    if name not in CHAT_FILES:
        core_kb_build_files.append(
            f'\t\t{bid_kb} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fid} /* {name} */; }};'
        )
        core_kb_sources.append(f'\t\t\t\t{bid_kb} /* {name} in Sources */,')

PBXPROJ = f"""// !$*UTF8*$!
{{
	archiveVersion = 1;
	classes = {{
	}};
	objectVersion = 56;
	objects = {{

/* Begin PBXBuildFile section */
		A10000000000000000000001 = {{isa = PBXBuildFile; productRef = A20000000000000000000001; }};
		A10000000000000000000002 = {{isa = PBXBuildFile; productRef = A20000000000000000000002; }};
		A10000000000000000000003 = {{isa = PBXBuildFile; productRef = A20000000000000000000003; }};
		A10000000000000000000004 = {{isa = PBXBuildFile; fileRef = A30000000000000000000001; }};
		A1000000000000000000000A = {{isa = PBXBuildFile; fileRef = A30000000000000000000004; }};
		A1000000000000000000000D = {{isa = PBXBuildFile; fileRef = A30000000000000000000006; }};
		A10000000000000000000005 = {{isa = PBXBuildFile; fileRef = A30000000000000000000002; }};
		A10000000000000000000007 = {{isa = PBXBuildFile; fileRef = A30000000000000000000003; }};
		A1000000000000000000000B = {{isa = PBXBuildFile; fileRef = A30000000000000000000005; }};
		A10000000000000000000006 = {{isa = PBXBuildFile; fileRef = A30000000000000000000002; }};
		A10000000000000000000008 = {{isa = PBXBuildFile; fileRef = A30000000000000000000003; }};
		A1000000000000000000000C = {{isa = PBXBuildFile; fileRef = A30000000000000000000005; }};
		B00100010000000000000001 /* NBIMEApp.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100010000000000000001 /* NBIMEApp.swift */; }};
		B00100950000000000000001 /* NBProfileSyncView.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100950000000000000001 /* NBProfileSyncView.swift */; }};
		B00100020000000000000001 /* NBConfig.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100020000000000000001 /* NBConfig.swift */; }};
		B00100030000000000000001 /* NBTextPipeline.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100030000000000000001 /* NBTextPipeline.swift */; }};
		B00100040000000000000001 /* NBASRClient.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100040000000000000001 /* NBASRClient.swift */; }};
		B00100910000000000000001 /* NBOpus.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100910000000000000001 /* NBOpus.swift */; }};
		B00100920000000000000001 /* NBVoiceGateway.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100920000000000000001 /* NBVoiceGateway.swift */; }};
		B00100930000000000000001 /* NBVoiceTurn.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100930000000000000001 /* NBVoiceTurn.swift */; }};
		B00100050000000000000001 /* NBAntigravityHalo.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100050000000000000001 /* NBAntigravityHalo.swift */; }};
		B00100940000000000000001 /* NBAISystem.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100940000000000000001 /* NBAISystem.swift */; }};
		B00100060000000000000001 /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = F00100060000000000000001 /* Assets.xcassets */; }};
		B00100070000000000000001 /* NBIMEKeyboard.appex in Embed Foundation Extensions */ = {{isa = PBXBuildFile; fileRef = P00200010000000000000001 /* NBIMEKeyboard.appex */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};

		B00200010000000000000001 /* KeyboardViewController.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00200010000000000000001 /* KeyboardViewController.swift */; }};
		B00200020000000000000001 /* WebAudioBridge.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00200020000000000000001 /* WebAudioBridge.swift */; }};
		B00200070000000000000001 /* NBCanvasGesture.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00200050000000000000001 /* NBCanvasGesture.swift */; }};
		B00200080000000000000001 /* NBInputEngine.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00200060000000000000001 /* NBInputEngine.swift */; }};
		B00200090000000000000001 /* NBClipboardBanner.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00200070000000000000001 /* NBClipboardBanner.swift */; }};
		B00200100000000000000001 /* NBTypingKeyboardView.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00200080000000000000001 /* NBTypingKeyboardView.swift */; }};
		B00200110000000000000001 /* NBAIPanelView.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00200090000000000000001 /* NBAIPanelView.swift */; }};
		B00200030000000000000001 /* NBConfig.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100020000000000000001 /* NBConfig.swift */; }};
		B00200040000000000000001 /* NBTextPipeline.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100030000000000000001 /* NBTextPipeline.swift */; }};
		B00200050000000000000001 /* NBASRClient.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100040000000000000001 /* NBASRClient.swift */; }};
		B00200910000000000000001 /* NBOpus.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100910000000000000001 /* NBOpus.swift */; }};
		B00200920000000000000001 /* NBVoiceGateway.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100920000000000000001 /* NBVoiceGateway.swift */; }};
		B00200930000000000000001 /* NBVoiceTurn.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100930000000000000001 /* NBVoiceTurn.swift */; }};
		B00200940000000000000001 /* NBAISystem.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100940000000000000001 /* NBAISystem.swift */; }};
		B00200060000000000000001 /* NBAntigravityHalo.swift in Sources */ = {{isa = PBXBuildFile; fileRef = F00100050000000000000001 /* NBAntigravityHalo.swift */; }};
{chr(10).join(core_app_build_files)}
{chr(10).join(core_kb_build_files)}
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
		D00100010000000000000001 /* PBXContainerItemProxy */ = {{
			isa = PBXContainerItemProxy;
			containerPortal = R00100010000000000000001 /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = T00200010000000000000001;
			remoteInfo = NBIMEKeyboard;
		}};
/* End PBXContainerItemProxy section */

/* Begin PBXCopyFilesBuildPhase section */
		C00100010000000000000001 /* Embed Foundation Extensions */ = {{
			isa = PBXCopyFilesBuildPhase;
			buildActionMask = 2147483647;
			dstPath = "";
			dstSubfolderSpec = 13;
			files = (
				B00100070000000000000001 /* NBIMEKeyboard.appex in Embed Foundation Extensions */,
			);
			name = "Embed Foundation Extensions";
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXCopyFilesBuildPhase section */

/* Begin PBXFileReference section */
		A30000000000000000000001 = {{isa = PBXFileReference; lastKnownFileType = folder; path = RoseDragon; sourceTree = "<group>"; }};
		A30000000000000000000004 = {{isa = PBXFileReference; lastKnownFileType = folder; path = Murloc; sourceTree = "<group>"; }};
		A30000000000000000000006 = {{isa = PBXFileReference; lastKnownFileType = folder; path = RimeResources/RimeData; sourceTree = "<group>"; }};
		A30000000000000000000002 = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBRemote.swift; sourceTree = "<group>"; }};
		A30000000000000000000003 = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBRoseArt.swift; sourceTree = "<group>"; }};
		A30000000000000000000005 = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBMurlocView.swift; sourceTree = "<group>"; }};
		P00100010000000000000001 /* NBIME.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = NBIME.app; sourceTree = BUILT_PRODUCTS_DIR; }};
		P00200010000000000000001 /* NBIMEKeyboard.appex */ = {{isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = NBIMEKeyboard.appex; sourceTree = BUILT_PRODUCTS_DIR; }};

		F00100010000000000000001 /* NBIMEApp.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = App/NBIMEApp.swift; sourceTree = "<group>"; }};
		F00100950000000000000001 /* NBProfileSyncView.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = App/NBProfileSyncView.swift; sourceTree = "<group>"; }};
		F00100020000000000000001 /* NBConfig.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBConfig.swift; sourceTree = "<group>"; }};
		F00100030000000000000001 /* NBTextPipeline.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBTextPipeline.swift; sourceTree = "<group>"; }};
		F00100040000000000000001 /* NBASRClient.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBASRClient.swift; sourceTree = "<group>"; }};
		F00100910000000000000001 /* NBOpus.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBOpus.swift; sourceTree = "<group>"; }};
		F00100920000000000000001 /* NBVoiceGateway.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBVoiceGateway.swift; sourceTree = "<group>"; }};
		F00100930000000000000001 /* NBVoiceTurn.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBVoiceTurn.swift; sourceTree = "<group>"; }};
		F00100940000000000000001 /* NBAISystem.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBAISystem.swift; sourceTree = "<group>"; }};
		F00100050000000000000001 /* NBAntigravityHalo.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Shared/NBAntigravityHalo.swift; sourceTree = "<group>"; }};
		F00100060000000000000001 /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = App/Assets.xcassets; sourceTree = "<group>"; }};
		F00100070000000000000001 /* App/Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = App/Info.plist; sourceTree = "<group>"; }};
		F00100080000000000000001 /* App/NBIME.entitlements */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = App/NBIME.entitlements; sourceTree = "<group>"; }};

		F00200010000000000000001 /* KeyboardViewController.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Keyboard/KeyboardViewController.swift; sourceTree = "<group>"; }};
		F00200020000000000000001 /* WebAudioBridge.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Keyboard/WebAudioBridge.swift; sourceTree = "<group>"; }};
		F00200050000000000000001 /* NBCanvasGesture.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Keyboard/NBCanvasGesture.swift; sourceTree = "<group>"; }};
		F00200060000000000000001 /* NBInputEngine.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Keyboard/NBInputEngine.swift; sourceTree = "<group>"; }};
		F00200070000000000000001 /* NBClipboardBanner.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Keyboard/NBClipboardBanner.swift; sourceTree = "<group>"; }};
		F00200080000000000000001 /* NBTypingKeyboardView.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Keyboard/NBTypingKeyboardView.swift; sourceTree = "<group>"; }};
		F00200090000000000000001 /* NBAIPanelView.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Keyboard/NBAIPanelView.swift; sourceTree = "<group>"; }};
		F00200030000000000000001 /* Keyboard/Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Keyboard/Info.plist; sourceTree = "<group>"; }};
		F00200040000000000000001 /* Keyboard/NBIMEKeyboard.entitlements */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = Keyboard/NBIMEKeyboard.entitlements; sourceTree = "<group>"; }};
{chr(10).join(core_file_refs)}
/* End PBXFileReference section */

		A40000000000000000000001 = {{isa = XCLocalSwiftPackageReference; relativePath = Tunnel; }};
		A40000000000000000000002 = {{isa = XCLocalSwiftPackageReference; relativePath = RimeBridge; }};
		A20000000000000000000001 = {{isa = XCSwiftPackageProductDependency; package = A40000000000000000000001; productName = NBTunnel; }};
		A20000000000000000000002 = {{isa = XCSwiftPackageProductDependency; package = A40000000000000000000001; productName = NBTunnel; }};
		A20000000000000000000003 = {{isa = XCSwiftPackageProductDependency; package = A40000000000000000000002; productName = NBRime; }};

/* Begin PBXFrameworksBuildPhase section */
		K00100010000000000000001 /* Frameworks */ = {{
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A10000000000000000000001,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
		K00200010000000000000001 /* Frameworks */ = {{
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A10000000000000000000002,
				A10000000000000000000003,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		G00100010000000000000001 = {{
			isa = PBXGroup;
			children = (
				A30000000000000000000001,
				A30000000000000000000004,
				A30000000000000000000006,
				A30000000000000000000002,
				A30000000000000000000003,
				A30000000000000000000005,
				G00100020000000000000001 /* App */,
				G00100030000000000000001 /* Keyboard */,
				G00100040000000000000001 /* Shared */,
				G00100060000000000000001 /* DesktopCore */,
				G00100050000000000000001 /* Products */,
			);
			sourceTree = "<group>";
		}};
		G00100020000000000000001 /* App */ = {{
			isa = PBXGroup;
			children = (
				F00100010000000000000001 /* NBIMEApp.swift */,
				F00100950000000000000001 /* NBProfileSyncView.swift */,
				F00100060000000000000001 /* Assets.xcassets */,
				F00100070000000000000001 /* App/Info.plist */,
				F00100080000000000000001 /* App/NBIME.entitlements */,
			);
			name = App;
			sourceTree = "<group>";
		}};
		G00100030000000000000001 /* Keyboard */ = {{
			isa = PBXGroup;
			children = (
				F00200010000000000000001 /* KeyboardViewController.swift */,
				F00200020000000000000001 /* WebAudioBridge.swift */,
				F00200050000000000000001 /* NBCanvasGesture.swift */,
				F00200060000000000000001 /* NBInputEngine.swift */,
				F00200070000000000000001 /* NBClipboardBanner.swift */,
				F00200080000000000000001 /* NBTypingKeyboardView.swift */,
				F00200090000000000000001 /* NBAIPanelView.swift */,
				F00200030000000000000001 /* Keyboard/Info.plist */,
				F00200040000000000000001 /* Keyboard/NBIMEKeyboard.entitlements */,
			);
			name = Keyboard;
			sourceTree = "<group>";
		}};
		G00100040000000000000001 /* Shared */ = {{
			isa = PBXGroup;
			children = (
				F00100020000000000000001 /* NBConfig.swift */,
				F00100030000000000000001 /* NBTextPipeline.swift */,
				F00100040000000000000001 /* NBASRClient.swift */,
				F00100910000000000000001 /* NBOpus.swift */,
				F00100920000000000000001 /* NBVoiceGateway.swift */,
				F00100930000000000000001 /* NBVoiceTurn.swift */,
				F00100940000000000000001 /* NBAISystem.swift */,
				F00100050000000000000001 /* NBAntigravityHalo.swift */,
			);
			name = Shared;
			sourceTree = "<group>";
		}};
		G00100060000000000000001 /* DesktopCore */ = {{
			isa = PBXGroup;
			children = (
{chr(10).join(core_group_children)}
			);
			name = DesktopCore;
			sourceTree = "<group>";
		}};
		G00100050000000000000001 /* Products */ = {{
			isa = PBXGroup;
			children = (
				P00100010000000000000001 /* NBIME.app */,
				P00200010000000000000001 /* NBIMEKeyboard.appex */,
			);
			name = Products;
			sourceTree = "<group>";
		}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		T00100010000000000000001 /* NBIME */ = {{
			isa = PBXNativeTarget;
			buildConfigurationList = L00100010000000000000001 /* Build configuration list for PBXNativeTarget "NBIME" */;
			packageProductDependencies = (A20000000000000000000001,);
			buildPhases = (
				S00100010000000000000001 /* Sources */,
				K00100010000000000000001 /* Frameworks */,
				M00100010000000000000001 /* Resources */,
				C00100010000000000000001 /* Embed Foundation Extensions */,
			);
			buildRules = (
			);
			dependencies = (
				E00100010000000000000001 /* PBXTargetDependency */,
			);
			name = NBIME;
			productName = NBIME;
			productReference = P00100010000000000000001 /* NBIME.app */;
			productType = "com.apple.product-type.application";
		}};
		T00200010000000000000001 /* NBIMEKeyboard */ = {{
			isa = PBXNativeTarget;
			buildConfigurationList = L00200010000000000000001 /* Build configuration list for PBXNativeTarget "NBIMEKeyboard" */;
			packageProductDependencies = (A20000000000000000000002, A20000000000000000000003,);
			buildPhases = (
				S00200010000000000000001 /* Sources */,
				K00200010000000000000001 /* Frameworks */,
				M00200010000000000000001 /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = NBIMEKeyboard;
			productName = NBIMEKeyboard;
			productReference = P00200010000000000000001 /* NBIMEKeyboard.appex */;
			productType = "com.apple.product-type.app-extension";
		}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		R00100010000000000000001 /* Project object */ = {{
			isa = PBXProject;
			attributes = {{
				BuildIndependentTargetsInParallel = 1;
				LastSwiftUpdateCheck = 1600;
				LastUpgradeCheck = 1600;
				TargetAttributes = {{
					T00100010000000000000001 = {{
						CreatedOnToolsVersion = 16.0;
						DevelopmentTeam = {TEAM_ID};
						ProvisioningStyle = Automatic;
					}};
					T00200010000000000000001 = {{
						CreatedOnToolsVersion = 16.0;
						DevelopmentTeam = {TEAM_ID};
						ProvisioningStyle = Automatic;
					}};
				}};
			}};
			buildConfigurationList = L00000010000000000000001 /* Build configuration list for PBXProject "NBIME" */;
			compatibilityVersion = "Xcode 14.0";
			developmentRegion = "zh-Hans";
			hasScannedForEncodings = 0;
			knownRegions = (
				en,
				"zh-Hans",
				Base,
			);
			mainGroup = G00100010000000000000001;
			packageReferences = (A40000000000000000000001, A40000000000000000000002,);
			productRefGroup = G00100050000000000000001 /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				T00100010000000000000001 /* NBIME */,
				T00200010000000000000001 /* NBIMEKeyboard */,
			);
		}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
		M00100010000000000000001 /* Resources */ = {{
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				B00100060000000000000001 /* Assets.xcassets in Resources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
		M00200010000000000000001 /* Resources */ = {{
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A10000000000000000000004,
				A1000000000000000000000A,
				A1000000000000000000000D,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
		S00100010000000000000001 /* Sources */ = {{
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A10000000000000000000005,
				A10000000000000000000007,
				A1000000000000000000000B,
				B00100010000000000000001 /* NBIMEApp.swift in Sources */,
				B00100950000000000000001 /* NBProfileSyncView.swift in Sources */,
				B00100020000000000000001 /* NBConfig.swift in Sources */,
				B00100030000000000000001 /* NBTextPipeline.swift in Sources */,
				B00100040000000000000001 /* NBASRClient.swift in Sources */,
				B00100910000000000000001 /* NBOpus.swift in Sources */,
				B00100920000000000000001 /* NBVoiceGateway.swift in Sources */,
				B00100930000000000000001 /* NBVoiceTurn.swift in Sources */,
				B00100940000000000000001 /* NBAISystem.swift in Sources */,
				B00100050000000000000001 /* NBAntigravityHalo.swift in Sources */,
{chr(10).join(core_app_sources)}
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
		S00200010000000000000001 /* Sources */ = {{
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				A10000000000000000000006,
				A10000000000000000000008,
				A1000000000000000000000C,
				B00200010000000000000001 /* KeyboardViewController.swift in Sources */,
				B00200020000000000000001 /* WebAudioBridge.swift in Sources */,
				B00200070000000000000001 /* NBCanvasGesture.swift in Sources */,
				B00200080000000000000001 /* NBInputEngine.swift in Sources */,
				B00200090000000000000001 /* NBClipboardBanner.swift in Sources */,
				B00200100000000000000001 /* NBTypingKeyboardView.swift in Sources */,
				B00200110000000000000001 /* NBAIPanelView.swift in Sources */,
				B00200030000000000000001 /* NBConfig.swift in Sources */,
				B00200040000000000000001 /* NBTextPipeline.swift in Sources */,
				B00200050000000000000001 /* NBASRClient.swift in Sources */,
				B00200910000000000000001 /* NBOpus.swift in Sources */,
				B00200920000000000000001 /* NBVoiceGateway.swift in Sources */,
				B00200930000000000000001 /* NBVoiceTurn.swift in Sources */,
				B00200940000000000000001 /* NBAISystem.swift in Sources */,
				B00200060000000000000001 /* NBAntigravityHalo.swift in Sources */,
{chr(10).join(core_kb_sources)}
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
		E00100010000000000000001 /* PBXTargetDependency */ = {{
			isa = PBXTargetDependency;
			target = T00200010000000000000001 /* NBIMEKeyboard */;
			targetProxy = D00100010000000000000001 /* PBXContainerItemProxy */;
		}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
		X00000010000000000000001 /* Debug */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 2;
				DEVELOPMENT_TEAM = {TEAM_ID};
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				MARKETING_VERSION = 0.2.0;
				SDKROOT = iphoneos;
				SWIFT_OPTIMIZATION_LEVEL = "-Onone";
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = "1,2";
			}};
			name = Debug;
		}};
		X00000020000000000000001 /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CLANG_ENABLE_OBJC_ARC = YES;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 2;
				DEVELOPMENT_TEAM = {TEAM_ID};
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				MARKETING_VERSION = 0.2.0;
				SDKROOT = iphoneos;
				SWIFT_COMPILATION_MODE = wholemodule;
				SWIFT_OPTIMIZATION_LEVEL = "-O";
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = "1,2";
			}};
			name = Release;
		}};
		X00100010000000000000001 /* Debug */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = App/NBIME.entitlements;
				CODE_SIGN_STYLE = Automatic;
				DEVELOPMENT_TEAM = {TEAM_ID};
				INFOPLIST_FILE = App/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				PRODUCT_BUNDLE_IDENTIFIER = {APP_BUNDLE_ID};
				PRODUCT_NAME = "$(TARGET_NAME)";
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SUPPORTS_MACCATALYST = NO;
			}};
			name = Debug;
		}};
		X00100020000000000000001 /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = App/NBIME.entitlements;
				CODE_SIGN_STYLE = Automatic;
				DEVELOPMENT_TEAM = {TEAM_ID};
				INFOPLIST_FILE = App/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				PRODUCT_BUNDLE_IDENTIFIER = {APP_BUNDLE_ID};
				PRODUCT_NAME = "$(TARGET_NAME)";
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SUPPORTS_MACCATALYST = NO;
			}};
			name = Release;
		}};
		X00200010000000000000001 /* Debug */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				APPLICATION_EXTENSION_API_ONLY = YES;
				CODE_SIGN_ENTITLEMENTS = Keyboard/NBIMEKeyboard.entitlements;
				CODE_SIGN_STYLE = Automatic;
				DEVELOPMENT_TEAM = {TEAM_ID};
				INFOPLIST_FILE = Keyboard/Info.plist;
				SWIFT_OBJC_BRIDGING_HEADER = Keyboard/NBKeyboardBridge.h;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				PRODUCT_BUNDLE_IDENTIFIER = {KB_BUNDLE_ID};
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SUPPORTS_MACCATALYST = NO;
			}};
			name = Debug;
		}};
		X00200020000000000000001 /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				APPLICATION_EXTENSION_API_ONLY = YES;
				CODE_SIGN_ENTITLEMENTS = Keyboard/NBIMEKeyboard.entitlements;
				CODE_SIGN_STYLE = Automatic;
				DEVELOPMENT_TEAM = {TEAM_ID};
				INFOPLIST_FILE = Keyboard/Info.plist;
				SWIFT_OBJC_BRIDGING_HEADER = Keyboard/NBKeyboardBridge.h;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
					"@executable_path/../../Frameworks",
				);
				PRODUCT_BUNDLE_IDENTIFIER = {KB_BUNDLE_ID};
				PRODUCT_NAME = "$(TARGET_NAME)";
				SKIP_INSTALL = YES;
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SUPPORTS_MACCATALYST = NO;
			}};
			name = Release;
		}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
		L00000010000000000000001 /* Build configuration list for PBXProject "NBIME" */ = {{
			isa = XCConfigurationList;
			buildConfigurations = (
				X00000010000000000000001 /* Debug */,
				X00000020000000000000001 /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		}};
		L00100010000000000000001 /* Build configuration list for PBXNativeTarget "NBIME" */ = {{
			isa = XCConfigurationList;
			buildConfigurations = (
				X00100010000000000000001 /* Debug */,
				X00100020000000000000001 /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		}};
		L00200010000000000000001 /* Build configuration list for PBXNativeTarget "NBIMEKeyboard" */ = {{
			isa = XCConfigurationList;
			buildConfigurations = (
				X00200010000000000000001 /* Debug */,
				X00200020000000000000001 /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		}};
/* End XCConfigurationList section */
	}};
	rootObject = R00100010000000000000001 /* Project object */;
}}
"""

with open(os.path.join(PROJ_DIR, "project.pbxproj"), "w", encoding="utf-8") as f:
    f.write(PBXPROJ)

print("Generated", os.path.join(PROJ_DIR, "project.pbxproj"))
