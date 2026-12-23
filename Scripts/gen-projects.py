#!/usr/bin/env python3
"""
gen-projects.py - writes the Xcode project files for the BeyondSky engine, editor,
and standalone game project template.

Why a generator? Every engine file has to be listed in the project file. Doing that by
hand for dozens of files is slow and easy to get wrong. This script scans the folders
and rewrites the project files, so adding a file is: create it, run this script.

Usage:  python3 Scripts/gen-projects.py

It writes:
  Engine/BeyondSky.xcodeproj                    framework target + BeyondSkyTests
  Editor/BeyondSkyEditor.xcodeproj              editor app + EditorTests
  Template/__PROJECT_NAME__.xcodeproj           standalone game template for New Project
  BeyondSky.xcworkspace                         engine + editor together
  shared schemes for the buildable products

IDs are derived from names, so running the script twice gives identical output.
"""

import hashlib
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

SOURCE_EXTENSIONS = {".swift": "sourcecode.swift", ".metal": "sourcecode.metal"}


# ---------------------------------------------------------------------------
# Tiny old-style plist writer (the format .pbxproj uses)
# ---------------------------------------------------------------------------

def oid(*parts):
    """A stable 24-character hex identifier derived from the given names."""
    return hashlib.md5("|".join(parts).encode("utf-8")).hexdigest()[:24].upper()


_BARE = re.compile(r"^[A-Za-z0-9_./$]+$")


def quote(text):
    if text and _BARE.match(text):
        return text
    escaped = text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
    return '"' + escaped + '"'


def serialize(value, level=0):
    pad = "\t" * level
    inner = "\t" * (level + 1)
    if isinstance(value, dict):
        lines = ["{"]
        for key, item in value.items():
            lines.append("%s%s = %s;" % (inner, quote(key), serialize(item, level + 1)))
        lines.append(pad + "}")
        return "\n".join(lines)
    if isinstance(value, list):
        lines = ["("]
        for item in value:
            lines.append("%s%s," % (inner, serialize(item, level + 1)))
        lines.append(pad + ")")
        return "\n".join(lines)
    if isinstance(value, bool):
        return "YES" if value else "NO"
    return quote(str(value))


class Project:
    """Collects objects and writes a .pbxproj."""

    def __init__(self, name):
        self.name = name
        self.objects = {}

    def add(self, key, isa, **fields):
        identifier = oid(self.name, key)
        entry = {"isa": isa}
        entry.update(fields)
        self.objects[identifier] = entry
        return identifier

    def write(self, path, root_id):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        body = ["// !$*UTF8*$!", "{", "\tarchiveVersion = 1;", "\tclasses = {", "\t};",
                "\tobjectVersion = 56;", "\tobjects = {"]
        for identifier in sorted(self.objects):
            text = serialize(self.objects[identifier], 2)
            body.append("\t\t%s = %s;" % (identifier, text))
        body.append("\t};")
        body.append("\trootObject = %s;" % root_id)
        body.append("}")
        with open(path, "w") as handle:
            handle.write("\n".join(body) + "\n")


# ---------------------------------------------------------------------------
# File scanning
# ---------------------------------------------------------------------------

def scan(directory):
    """Returns sorted relative paths of source files under `directory`."""
    found = []
    base = os.path.join(ROOT, directory)
    if not os.path.isdir(base):
        return found
    for current, dirs, files in os.walk(base):
        dirs.sort()
        for name in sorted(files):
            if os.path.splitext(name)[1] in SOURCE_EXTENSIONS:
                full = os.path.join(current, name)
                found.append(os.path.relpath(full, base))
    return sorted(found)


def add_group_tree(project, group_key, folder_name, relative_files, file_ids):
    """Builds nested groups for a folder of files. Returns the top group's id."""
    tree = {}
    for rel in relative_files:
        parts = rel.split(os.sep)
        node = tree
        for part in parts[:-1]:
            node = node.setdefault(part, {})
        node[parts[-1]] = rel

    def build(node, key, name):
        children = []
        for child_name in sorted(node):
            child = node[child_name]
            if isinstance(child, dict):
                children.append(build(child, key + "/" + child_name, child_name))
            else:
                children.append(file_ids[child])
        return project.add("group:" + key, "PBXGroup", children=children, path=name,
                           sourceTree="<group>")

    return build(tree, group_key, folder_name)


def file_ref(project, owner, rel):
    ext = os.path.splitext(rel)[1]
    return project.add(
        "file:%s:%s" % (owner, rel), "PBXFileReference",
        lastKnownFileType=SOURCE_EXTENSIONS[ext], path=os.path.basename(rel),
        sourceTree="<group>")


# ---------------------------------------------------------------------------
# Build settings
# ---------------------------------------------------------------------------

def project_settings(debug, strict):
    settings = {
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "CLANG_ENABLE_MODULES": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "COPY_PHASE_STRIP": "NO",
        "ENABLE_STRICT_OBJC_MSGSEND": "YES",
        "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
        "GCC_C_LANGUAGE_STANDARD": "gnu17",
        "GCC_NO_COMMON_BLOCKS": "YES",
        "LOCALIZATION_PREFERS_STRING_CATALOGS": "YES",
        "MACOSX_DEPLOYMENT_TARGET": "14.0",
        "MTL_FAST_MATH": "YES",
        "SDKROOT": "macosx",
        "SWIFT_APPROACHABLE_CONCURRENCY": "YES",
        "SWIFT_STRICT_CONCURRENCY": "complete",
        "SWIFT_VERSION": "6.0",
    }
    if debug:
        settings.update({
            "DEBUG_INFORMATION_FORMAT": "dwarf",
            "ENABLE_TESTABILITY": "YES",
            "GCC_OPTIMIZATION_LEVEL": "0",
            "MTL_ENABLE_DEBUG_INFO": "INCLUDE_SOURCE",
            "ONLY_ACTIVE_ARCH": "YES",
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)",
            "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
        })
        if strict:
            settings["SWIFT_TREAT_WARNINGS_AS_ERRORS"] = "YES"
    else:
        settings.update({
            "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
            "ENABLE_NS_ASSERTIONS": "NO",
            "GCC_OPTIMIZATION_LEVEL": "s",
            "MTL_ENABLE_DEBUG_INFO": "NO",
            "SWIFT_COMPILATION_MODE": "wholemodule",
            "SWIFT_OPTIMIZATION_LEVEL": "-O",
            "VALIDATE_PRODUCT": "YES",
        })
    return settings


def config_list(project, key, debug_settings, release_settings):
    debug = project.add(key + ":Debug", "XCBuildConfiguration",
                        buildSettings=debug_settings, name="Debug")
    release = project.add(key + ":Release", "XCBuildConfiguration",
                          buildSettings=release_settings, name="Release")
    return project.add(key + ":List", "XCConfigurationList",
                       buildConfigurations=[debug, release],
                       defaultConfigurationIsVisible="0",
                       defaultConfigurationName="Release")


def build_phase(project, key, isa, files):
    return project.add(key, isa, buildActionMask="2147483647", files=files,
                       runOnlyForDeploymentPostprocessing="0")


# ---------------------------------------------------------------------------
# Engine project
# ---------------------------------------------------------------------------

ENGINE_TARGET_KEY = "target:BeyondSky"
ENGINE_PRODUCT_KEY = "product:BeyondSky"


def engine_ids():
    """The ids the editor project needs to refer to the engine project."""
    return oid("BeyondSky", ENGINE_TARGET_KEY), oid("BeyondSky", ENGINE_PRODUCT_KEY)


def make_engine_project():
    p = Project("BeyondSky")
    sources = scan("Engine/Sources")
    tests = scan("Engine/Tests")

    src_ids = {rel: file_ref(p, "src", rel) for rel in sources}
    test_ids = {rel: file_ref(p, "test", rel) for rel in tests}

    src_group = add_group_tree(p, "Sources", "Sources", sources, src_ids)
    test_group = add_group_tree(p, "Tests", "Tests", tests, test_ids)

    framework_ref = p.add(ENGINE_PRODUCT_KEY, "PBXFileReference",
                          explicitFileType="wrapper.framework", includeInIndex="0",
                          path="BeyondSky.framework", sourceTree="BUILT_PRODUCTS_DIR")
    tests_ref = p.add("product:BeyondSkyTests", "PBXFileReference",
                      explicitFileType="wrapper.cfbundle", includeInIndex="0",
                      path="BeyondSkyTests.xctest", sourceTree="BUILT_PRODUCTS_DIR")
    products = p.add("group:Products", "PBXGroup", children=[framework_ref, tests_ref],
                     name="Products", sourceTree="<group>")
    main_group = p.add("group:Main", "PBXGroup",
                       children=[src_group, test_group, products], sourceTree="<group>")

    project_id = oid("BeyondSky", "project")

    # --- framework target (shaders compile at runtime via RenderContext/SceneShaders; keep .metal refs in Navigator only)
    fw_sources = build_phase(p, "fw:sources", "PBXSourcesBuildPhase",
                             [p.add("bf:fw:" + rel, "PBXBuildFile", fileRef=src_ids[rel])
                              for rel in sources if not rel.endswith(".metal")])
    fw_frameworks = build_phase(p, "fw:frameworks", "PBXFrameworksBuildPhase", [])
    fw_resources = build_phase(p, "fw:resources", "PBXResourcesBuildPhase", [])

    framework_settings = {
        "CODE_SIGN_STYLE": "Automatic",
        "CURRENT_PROJECT_VERSION": "1",
        "GENERATE_INFOPLIST_FILE": "YES",
        "MACH_O_TYPE": "staticlib",
        "MARKETING_VERSION": "0.2.0",
        "PRODUCT_MODULE_NAME": "BeyondSky",
        "PRODUCT_NAME": "BeyondSky",
        "SKIP_INSTALL": "YES",
        "SWIFT_EMIT_LOC_STRINGS": "NO",
        "VERSIONING_SYSTEM": "apple-generic",
    }
    fw_configs = config_list(p, "fw:config", dict(framework_settings), dict(framework_settings))
    fw_target = p.add(ENGINE_TARGET_KEY, "PBXNativeTarget",
                      buildConfigurationList=fw_configs,
                      buildPhases=[fw_sources, fw_frameworks, fw_resources],
                      buildRules=[], dependencies=[], name="BeyondSky",
                      productName="BeyondSky", productReference=framework_ref,
                      productType="com.apple.product-type.framework")

    # --- test target
    link_file = p.add("bf:tests:link", "PBXBuildFile", fileRef=framework_ref)
    t_sources = build_phase(p, "t:sources", "PBXSourcesBuildPhase",
                            [p.add("bf:t:" + rel, "PBXBuildFile", fileRef=test_ids[rel])
                             for rel in tests])
    t_frameworks = build_phase(p, "t:frameworks", "PBXFrameworksBuildPhase", [link_file])
    t_resources = build_phase(p, "t:resources", "PBXResourcesBuildPhase", [])
    proxy = p.add("proxy:tests", "PBXContainerItemProxy", containerPortal=project_id,
                  proxyType="1", remoteGlobalIDString=fw_target, remoteInfo="BeyondSky")
    dependency = p.add("dep:tests", "PBXTargetDependency", name="BeyondSky", targetProxy=proxy)

    test_settings = {
        "CODE_SIGN_IDENTITY": "-",
        "CODE_SIGN_STYLE": "Automatic",
        "ENABLE_TESTING_SEARCH_PATHS": "YES",
        "FRAMEWORK_SEARCH_PATHS": ["$(inherited)", "$(BUILT_PRODUCTS_DIR)"],
        "GENERATE_INFOPLIST_FILE": "YES",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@loader_path/../Frameworks"],
        "PRODUCT_BUNDLE_IDENTIFIER": "com.beyondsky.engine.tests",
        "PRODUCT_NAME": "BeyondSkyTests",
        "SWIFT_EMIT_LOC_STRINGS": "NO",
    }
    t_configs = config_list(p, "t:config", dict(test_settings), dict(test_settings))
    t_target = p.add("target:BeyondSkyTests", "PBXNativeTarget",
                     buildConfigurationList=t_configs,
                     buildPhases=[t_sources, t_frameworks, t_resources],
                     buildRules=[], dependencies=[dependency], name="BeyondSkyTests",
                     productName="BeyondSkyTests", productReference=tests_ref,
                     productType="com.apple.product-type.bundle.unit-test")

    # The engine does heavy number crunching (terrain, roads, scattering). Unoptimised
    # Swift is 10-50x slower, which would make tests and the editor crawl, so the engine
    # is optimised even in Debug. Tests still work: testability stays on.
    debug_settings = project_settings(True, True)
    debug_settings["SWIFT_OPTIMIZATION_LEVEL"] = "-O"
    project_configs = config_list(p, "project:config", debug_settings, project_settings(False, True))
    p.objects[project_id] = {
        "isa": "PBXProject",
        "attributes": {"BuildIndependentTargetsInParallel": "1",
                       "LastSwiftUpdateCheck": "2700", "LastUpgradeCheck": "2700"},
        "buildConfigurationList": project_configs,
        "compatibilityVersion": "Xcode 14.0",
        "developmentRegion": "en",
        "hasScannedForEncodings": "0",
        "knownRegions": ["en", "Base"],
        "mainGroup": main_group,
        "productRefGroup": products,
        "projectDirPath": "",
        "projectRoot": "",
        "targets": [fw_target, t_target],
    }
    p.write(os.path.join(ROOT, "Engine/BeyondSky.xcodeproj/project.pbxproj"), project_id)

    write_scheme(
        os.path.join(ROOT, "Engine/BeyondSky.xcodeproj/xcshareddata/xcschemes/BeyondSky.xcscheme"),
        container="BeyondSky.xcodeproj",
        main=(fw_target, "BeyondSky.framework", "BeyondSky"),
        tests=(t_target, "BeyondSkyTests.xctest", "BeyondSkyTests"),
        runnable=False)


# ---------------------------------------------------------------------------
# Editor project
# ---------------------------------------------------------------------------

def make_editor_project():
    p = Project("BeyondSkyEditor")
    sources = scan("Editor/Sources")
    tests = scan("Editor/Tests")
    # The tests compile the editor's logic (everything under Core/) directly, so they
    # do not need to launch the app.
    core = [rel for rel in sources if rel.startswith("Core" + os.sep)]

    src_ids = {rel: file_ref(p, "src", rel) for rel in sources}
    test_ids = {rel: file_ref(p, "test", rel) for rel in tests}
    src_group = add_group_tree(p, "Sources", "Sources", sources, src_ids)
    test_group = add_group_tree(p, "Tests", "Tests", tests, test_ids)

    engine_target_id, engine_product_id = engine_ids()
    engine_proj = p.add("ref:engineproject", "PBXFileReference",
                        lastKnownFileType="wrapper.pb-project",
                        path="../Engine/BeyondSky.xcodeproj", sourceTree="<group>")
    product_proxy = p.add("proxy:product", "PBXContainerItemProxy",
                          containerPortal=engine_proj, proxyType="2",
                          remoteGlobalIDString=engine_product_id, remoteInfo="BeyondSky")
    framework_proxy = p.add("refproxy:framework", "PBXReferenceProxy",
                            fileType="wrapper.framework", path="BeyondSky.framework",
                            remoteRef=product_proxy, sourceTree="BUILT_PRODUCTS_DIR")
    engine_products = p.add("group:EngineProducts", "PBXGroup", children=[framework_proxy],
                            name="Products", sourceTree="<group>")
    frameworks_group = p.add("group:Frameworks", "PBXGroup", children=[engine_proj],
                             name="Frameworks", sourceTree="<group>")

    app_ref = p.add("product:app", "PBXFileReference", explicitFileType="wrapper.application",
                    includeInIndex="0", path="BeyondSky Editor.app",
                    sourceTree="BUILT_PRODUCTS_DIR")
    tests_ref = p.add("product:tests", "PBXFileReference", explicitFileType="wrapper.cfbundle",
                      includeInIndex="0", path="EditorTests.xctest",
                      sourceTree="BUILT_PRODUCTS_DIR")
    products = p.add("group:Products", "PBXGroup", children=[app_ref, tests_ref],
                     name="Products", sourceTree="<group>")
    main_group = p.add("group:Main", "PBXGroup",
                       children=[src_group, test_group, frameworks_group, products],
                       sourceTree="<group>")

    project_id = oid("BeyondSkyEditor", "project")

    def engine_dependency(key):
        proxy = p.add("proxy:" + key, "PBXContainerItemProxy", containerPortal=engine_proj,
                      proxyType="1", remoteGlobalIDString=engine_target_id,
                      remoteInfo="BeyondSky")
        return p.add("dep:" + key, "PBXTargetDependency", name="BeyondSky", targetProxy=proxy)

    # --- app target
    app_sources = build_phase(p, "app:sources", "PBXSourcesBuildPhase",
                              [p.add("bf:app:" + rel, "PBXBuildFile", fileRef=src_ids[rel])
                               for rel in sources])
    app_link = p.add("bf:app:link", "PBXBuildFile", fileRef=framework_proxy)
    app_frameworks = build_phase(p, "app:frameworks", "PBXFrameworksBuildPhase", [app_link])
    app_resources = build_phase(p, "app:resources", "PBXResourcesBuildPhase", [])
    app_settings = {
        "CODE_SIGN_IDENTITY": "-",
        "CODE_SIGN_STYLE": "Automatic",
        "COMBINE_HIDPI_IMAGES": "YES",
        "CURRENT_PROJECT_VERSION": "1",
        "FRAMEWORK_SEARCH_PATHS": ["$(inherited)", "$(BUILT_PRODUCTS_DIR)"],
        "GENERATE_INFOPLIST_FILE": "YES",
        "INFOPLIST_KEY_CFBundleDisplayName": "BeyondSky Editor",
        "INFOPLIST_KEY_LSApplicationCategoryType": "public.app-category.developer-tools",
        "INFOPLIST_KEY_NSHumanReadableCopyright": "",
        "INFOPLIST_KEY_NSPrincipalClass": "NSApplication",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/../Frameworks"],
        "MARKETING_VERSION": "0.1.0",
        "PRODUCT_BUNDLE_IDENTIFIER": "com.beyondsky.editor",
        "PRODUCT_NAME": "BeyondSky Editor",
        "SWIFT_EMIT_LOC_STRINGS": "YES",
    }
    app_configs = config_list(p, "app:config", dict(app_settings), dict(app_settings))
    app_target = p.add("target:app", "PBXNativeTarget", buildConfigurationList=app_configs,
                       buildPhases=[app_sources, app_frameworks, app_resources],
                       buildRules=[], dependencies=[engine_dependency("app")],
                       name="BeyondSkyEditor", productName="BeyondSkyEditor",
                       productReference=app_ref,
                       productType="com.apple.product-type.application")

    # --- test target (compiles Core directly)
    t_files = [p.add("bf:t:core:" + rel, "PBXBuildFile", fileRef=src_ids[rel]) for rel in core]
    t_files += [p.add("bf:t:" + rel, "PBXBuildFile", fileRef=test_ids[rel]) for rel in tests]
    t_sources = build_phase(p, "t:sources", "PBXSourcesBuildPhase", t_files)
    t_link = p.add("bf:t:link", "PBXBuildFile", fileRef=framework_proxy)
    t_frameworks = build_phase(p, "t:frameworks", "PBXFrameworksBuildPhase", [t_link])
    t_resources = build_phase(p, "t:resources", "PBXResourcesBuildPhase", [])
    test_settings = {
        "CODE_SIGN_IDENTITY": "-",
        "CODE_SIGN_STYLE": "Automatic",
        "ENABLE_TESTING_SEARCH_PATHS": "YES",
        "FRAMEWORK_SEARCH_PATHS": ["$(inherited)", "$(BUILT_PRODUCTS_DIR)"],
        "GENERATE_INFOPLIST_FILE": "YES",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@loader_path/../Frameworks"],
        "PRODUCT_BUNDLE_IDENTIFIER": "com.beyondsky.editor.tests",
        "PRODUCT_NAME": "EditorTests",
        "SWIFT_EMIT_LOC_STRINGS": "NO",
    }
    t_configs = config_list(p, "t:config", dict(test_settings), dict(test_settings))
    t_target = p.add("target:tests", "PBXNativeTarget", buildConfigurationList=t_configs,
                     buildPhases=[t_sources, t_frameworks, t_resources],
                     buildRules=[], dependencies=[engine_dependency("tests")],
                     name="EditorTests", productName="EditorTests",
                     productReference=tests_ref,
                     productType="com.apple.product-type.bundle.unit-test")

    project_configs = config_list(p, "project:config",
                                  project_settings(True, False), project_settings(False, False))
    p.objects[project_id] = {
        "isa": "PBXProject",
        "attributes": {"BuildIndependentTargetsInParallel": "1",
                       "LastSwiftUpdateCheck": "2700", "LastUpgradeCheck": "2700"},
        "buildConfigurationList": project_configs,
        "compatibilityVersion": "Xcode 14.0",
        "developmentRegion": "en",
        "hasScannedForEncodings": "0",
        "knownRegions": ["en", "Base"],
        "mainGroup": main_group,
        "productRefGroup": products,
        "projectDirPath": "",
        "projectReferences": [{"ProductGroup": engine_products, "ProjectRef": engine_proj}],
        "projectRoot": "",
        "targets": [app_target, t_target],
    }
    p.write(os.path.join(ROOT, "Editor/BeyondSkyEditor.xcodeproj/project.pbxproj"), project_id)

    write_scheme(
        os.path.join(ROOT, "Editor/BeyondSkyEditor.xcodeproj/xcshareddata/xcschemes/BeyondSkyEditor.xcscheme"),
        container="BeyondSkyEditor.xcodeproj",
        main=(app_target, "BeyondSky Editor.app", "BeyondSkyEditor"),
        tests=(t_target, "EditorTests.xctest", "EditorTests"),
        runnable=True)


# ---------------------------------------------------------------------------
# Template project (for standalone BeyondSky games generated by the Editor)
# ---------------------------------------------------------------------------

def make_template_project():
    p = Project("BeyondSkyTemplate")
    sources = scan("Template/Sources")
    src_ids = {rel: file_ref(p, "src", rel) for rel in sources}
    src_group = add_group_tree(p, "Sources", "Sources", sources, src_ids)

    framework_ref = p.add("ref:framework", "PBXFileReference",
                          lastKnownFileType="wrapper.xcframework",
                          name="BeyondSky.xcframework", path="BeyondSky.xcframework",
                          sourceTree="<group>")
    engine_group = p.add("group:Engine", "PBXGroup", children=[framework_ref],
                         path="Engine", sourceTree="<group>")

    content_ref = p.add("ref:content", "PBXFileReference",
                        lastKnownFileType="folder", path="Content",
                        sourceTree="<group>")
    project_json_ref = p.add("ref:projectjson", "PBXFileReference",
                             lastKnownFileType="text.json", path="BeyondSky.project.json",
                             sourceTree="<group>")
    optional_ref = p.add("ref:optional", "PBXFileReference",
                         lastKnownFileType="folder", path="Optional",
                         sourceTree="<group>")

    app_ref = p.add("product:app", "PBXFileReference", explicitFileType="wrapper.application",
                    includeInIndex="0", path="__PROJECT_NAME__.app",
                    sourceTree="BUILT_PRODUCTS_DIR")
    products = p.add("group:Products", "PBXGroup", children=[app_ref],
                     name="Products", sourceTree="<group>")
    main_group = p.add("group:Main", "PBXGroup",
                       children=[project_json_ref, src_group, content_ref, engine_group, optional_ref, products],
                       sourceTree="<group>")

    project_id = oid("BeyondSkyTemplate", "project")

    app_sources = build_phase(p, "app:sources", "PBXSourcesBuildPhase",
                              [p.add("bf:app:" + rel, "PBXBuildFile", fileRef=src_ids[rel])
                               for rel in sources])
    app_link = p.add("bf:app:link", "PBXBuildFile", fileRef=framework_ref)
    app_frameworks = build_phase(p, "app:frameworks", "PBXFrameworksBuildPhase", [app_link])
    res_content = p.add("bf:app:content", "PBXBuildFile", fileRef=content_ref)
    res_json = p.add("bf:app:projectjson", "PBXBuildFile", fileRef=project_json_ref)
    app_resources = build_phase(p, "app:resources", "PBXResourcesBuildPhase",
                                [res_content, res_json])

    app_settings = {
        "CODE_SIGN_IDENTITY": "-",
        "CODE_SIGN_STYLE": "Automatic",
        "COMBINE_HIDPI_IMAGES": "YES",
        "CURRENT_PROJECT_VERSION": "1",
        "FRAMEWORK_SEARCH_PATHS": ["$(inherited)", "$(SRCROOT)/Engine"],
        "GENERATE_INFOPLIST_FILE": "YES",
        "INFOPLIST_KEY_CFBundleDisplayName": "__PROJECT_NAME__",
        "INFOPLIST_KEY_LSApplicationCategoryType": "public.app-category.games",
        "INFOPLIST_KEY_NSHumanReadableCopyright": "",
        "INFOPLIST_KEY_NSPrincipalClass": "NSApplication",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/../Frameworks"],
        "MARKETING_VERSION": "0.1.0",
        "PRODUCT_BUNDLE_IDENTIFIER": "__BUNDLE_ID__",
        "PRODUCT_MODULE_NAME": "__MODULE_NAME__",
        "PRODUCT_NAME": "__PROJECT_NAME__",
        "SWIFT_EMIT_LOC_STRINGS": "YES",
    }
    app_configs = config_list(p, "app:config", dict(app_settings), dict(app_settings))
    app_target = p.add("target:app", "PBXNativeTarget", buildConfigurationList=app_configs,
                       buildPhases=[app_sources, app_frameworks, app_resources],
                       buildRules=[], dependencies=[],
                       name="__PROJECT_NAME__", productName="__PROJECT_NAME__",
                       productReference=app_ref,
                       productType="com.apple.product-type.application")

    project_configs = config_list(p, "project:config",
                                  project_settings(True, False), project_settings(False, False))
    p.objects[project_id] = {
        "isa": "PBXProject",
        "attributes": {"BuildIndependentTargetsInParallel": "1",
                       "LastSwiftUpdateCheck": "2700", "LastUpgradeCheck": "2700"},
        "buildConfigurationList": project_configs,
        "compatibilityVersion": "Xcode 14.0",
        "developmentRegion": "en",
        "hasScannedForEncodings": "0",
        "knownRegions": ["en", "Base"],
        "mainGroup": main_group,
        "productRefGroup": products,
        "projectDirPath": "",
        "projectRoot": "",
        "targets": [app_target],
    }
    p.write(os.path.join(ROOT, "Template/__PROJECT_NAME__.xcodeproj/project.pbxproj"), project_id)

    main_ref = buildable(app_target, "__PROJECT_NAME__.app", "__PROJECT_NAME__", "__PROJECT_NAME__.xcodeproj")
    scheme_path = os.path.join(
        ROOT,
        "Template/__PROJECT_NAME__.xcodeproj/xcshareddata/xcschemes/__PROJECT_NAME__.xcscheme"
    )
    os.makedirs(os.path.dirname(scheme_path), exist_ok=True)
    with open(scheme_path, "w") as handle:
        handle.write("""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "2700" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            %s
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">%s</BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
""" % (main_ref, main_ref))


# ---------------------------------------------------------------------------
# Schemes and workspace
# ---------------------------------------------------------------------------

def buildable(identifier, product, name, container):
    return (
        '<BuildableReference BuildableIdentifier = "primary" '
        'BlueprintIdentifier = "%s" BuildableName = "%s" BlueprintName = "%s" '
        'ReferencedContainer = "container:%s"></BuildableReference>'
        % (identifier, product, name, container))


def write_scheme(path, container, main, tests, runnable):
    main_id, main_product, main_name = main
    test_id, test_product, test_name = tests
    main_ref = buildable(main_id, main_product, main_name, container)
    test_ref = buildable(test_id, test_product, test_name, container)
    launch_runnable = ""
    if runnable:
        launch_runnable = "<BuildableProductRunnable runnableDebuggingMode = \"0\">%s</BuildableProductRunnable>" % main_ref
    xml = """<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "2700" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForArchiving = "YES" buildForProfiling = "YES" buildForAnalyzing = "YES">
            %s
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference skipped = "NO">
            %s
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" allowLocationSimulation = "YES">
      %s
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
""" % (main_ref, test_ref, launch_runnable)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as handle:
        handle.write(xml)


def write_workspace():
    path = os.path.join(ROOT, "BeyondSky.xcworkspace/contents.xcworkspacedata")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as handle:
        handle.write("""<?xml version="1.0" encoding="UTF-8"?>
<Workspace version = "1.0">
   <FileRef location = "group:Engine/BeyondSky.xcodeproj"></FileRef>
   <FileRef location = "group:Editor/BeyondSkyEditor.xcodeproj"></FileRef>
</Workspace>
""")


def main():
    make_engine_project()
    if os.path.isdir(os.path.join(ROOT, "Editor/Sources")):
        make_editor_project()
    if os.path.isdir(os.path.join(ROOT, "Template/Sources")):
        make_template_project()
    write_workspace()
    print("Projects written.")


if __name__ == "__main__":
    sys.exit(main())
