import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

import generate_xcode_project as project
from app_configuration import (PUBLIC_SETTINGS, build_settings, compiled_metadata,
                               load_configuration, privacy_manifest_profile, require_private_release_metadata, require_release_metadata,
                               valid_page_url, valid_support_email, valid_operator_name)
from check_built_app import SHARE_ACTIVATION_RULE, verify_built_app, verify_distribution_entitlements


class AppConfigurationTests(unittest.TestCase):

    def test_app_resource_uses_configuration_and_reachable_household_access(self):
        endpoints = {"serviceURL": "https://service.grocery-app.com", "supabaseURL": "https://auth.grocery-app.com",
                     "publishableKey": "sb_publishable_review"}
        for release, selected in (({}, "Private"), ({"publicWebsiteURL": "https://grocery-app.com"}, "Private"),
                                  ({"emailOTPEnabled": True}, "Connected"), (endpoints, "Connected"),
                                  ({**endpoints, "serviceURL": ""}, "Private")):
            with self.subTest(release=release), patch.object(project, "load_configuration", return_value=release), \
                    patch.object(project, "OBJECTS", {}):
                project.outputs()
                phase = project.OBJECTS[project.ident("app:resources")]
                paths = [project.OBJECTS[project.OBJECTS[identifier]["fileRef"]]["path"] for identifier in phase["files"]]
                self.assertEqual([p for p in paths if p.endswith(".xcprivacy")],
                                 ["Resources/Privacy/$(RITC_PRIVACY_PROFILE)/PrivacyInfo.xcprivacy"])
                for name, expected in (("Release", selected), ("Debug", "Connected"), ("Staging", "Connected")):
                    settings = project.OBJECTS[project.ident("config:app:" + name)]["buildSettings"]
                    self.assertEqual(settings["RITC_PRIVACY_PROFILE"], expected)


    def test_regional_age_check_is_an_explicit_boolean_in_its_own_environment(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            config = root / "config"
            config.mkdir()
            staging = config / "staging.json"
            staging.write_text(json.dumps({"regionalAgeCheckEnabled": True}))
            self.assertEqual(build_settings(load_configuration(root, "Staging"), "Staging")
                             ["RITC_REGIONAL_AGE_CHECK_ENABLED"], "YES")
            self.assertEqual(compiled_metadata(load_configuration(root, "Release"), "Release")
                             ["RITCRegionalAgeCheckEnabled"], "NO")
            staging.write_text(json.dumps({"regionalAgeCheckEnabled": "false"}))
            with self.assertRaisesRegex(ValueError, "regionalAgeCheckEnabled must be a JSON boolean"):
                load_configuration(root, "Staging")

    def test_generated_project_enables_only_the_selected_app_environment(self):
        def configuration(_root, name):
            return {"regionalAgeCheckEnabled": name == "Staging"}

        with patch.object(project, "load_configuration", configuration), patch.object(project, "OBJECTS", {}):
            project.outputs()
            for name in ("Debug", "Staging", "Release"):
                enabled = name == "Staging"
                app = project.OBJECTS[project.ident(f"config:app:{name}")]["buildSettings"]
                self.assertEqual(app["RITC_REGIONAL_AGE_CHECK_ENABLED"], "YES" if enabled else "NO")
                expected = "AppRegionalAge" if enabled else "App"
                self.assertEqual(app["CODE_SIGN_ENTITLEMENTS"], f"Configuration/{expected}.entitlements")
                for extension in ("share", "widget"):
                    settings = project.OBJECTS[project.ident(f"config:{extension}:{name}")]["buildSettings"]
                    self.assertEqual(settings["CODE_SIGN_ENTITLEMENTS"], f"Configuration/{extension.title()}.entitlements")

    def test_age_entitlement_extends_only_the_app_entitlements(self):
        folder = Path(__file__).resolve().parents[1] / "ios/Configuration"
        key = "com.apple.developer.declared-age-range"
        standard = plistlib.loads((folder / "App.entitlements").read_bytes())
        opted_in = plistlib.loads((folder / "AppRegionalAge.entitlements").read_bytes())
        self.assertEqual(opted_in, {**standard, key: True})
        for name in ("App", "Widget", "Share"):
            self.assertNotIn(key, plistlib.loads((folder / f"{name}.entitlements").read_bytes()))

    def test_app_store_archive_and_export_use_the_same_manual_profiles(self):
        folder = Path(__file__).resolve().parents[1] / "config"
        options = plistlib.loads((folder / "AppStoreExport.plist").read_bytes())
        settings = dict(line.split(" = ", 1) for line in (folder / "AppStoreDistribution.xcconfig").read_text().splitlines())
        self.assertEqual(options["destination"], "export")
        self.assertEqual(options["method"], "app-store-connect")
        self.assertIs(options["manageAppVersionAndBuildNumber"], False)
        self.assertEqual(options["signingStyle"], settings["CODE_SIGN_STYLE"].lower())
        self.assertEqual(options["signingCertificate"], settings["CODE_SIGN_IDENTITY"])
        self.assertEqual(options["teamID"], settings["DEVELOPMENT_TEAM"])
        self.assertEqual(settings["PROVISIONING_PROFILE_SPECIFIER"], "$(RITC_PROFILE_$(TARGET_NAME))")
        self.assertEqual(options["provisioningProfiles"], {
            "dev.roominthecart.app" + suffix: settings["RITC_PROFILE_RoomInTheCart" + target]
            for suffix, target in (("", ""), (".share", "Share"), (".widget", "Widget"))
        })

    def test_staging_scheme_keeps_tests_profiles_and_archives_in_the_staging_environment(self):
        schemes = Path(__file__).resolve().parents[1] / "ios/RoomInTheCart.xcodeproj/xcshareddata/xcschemes"
        staging = ET.parse(schemes / "RoomInTheCart-Staging.xcscheme")
        for action in ("TestAction", "LaunchAction", "ProfileAction", "AnalyzeAction", "ArchiveAction"):
            with self.subTest(action=action):
                self.assertEqual(staging.find(action).get("buildConfiguration"), "Staging")
        selected = staging.findall("TestAction/Testables/TestableReference/SelectedTests/Test")
        self.assertEqual({test.get("Identifier") for test in selected}, {"StagingServiceTests", "StagingHelpUITests"})
        release = ET.parse(schemes / "RoomInTheCart-Release.xcscheme")
        self.assertEqual(release.find("ArchiveAction").get("buildConfiguration"), "Release")
    def test_release_does_not_inherit_staging(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "config").mkdir()
            (root / "config/staging.json").write_text(json.dumps({"serviceURL": "https://staging.grocery-app.com", "publishableKey": "sb_publishable_staging", "supportURL": "https://staging.grocery-app.com/support"}))
            self.assertEqual(load_configuration(root, "Release"), {})
            release = compiled_metadata(load_configuration(root, "Release"), "Release")
            self.assertEqual(release["HouseholdServiceURL"], "")
            self.assertEqual(release["SupportURL"], "")
            self.assertEqual(release["SupabasePublishableKey"], "")
            self.assertEqual(release["RITCBuildEnvironment"], "Release")

    def test_release_backend_origins_and_client_key_must_differ_from_staging(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "config").mkdir()
            staging = {
                "environment": "staging", "supabaseURL": "https://staging-auth.grocery-app.com",
                "serviceURL": "https://staging-service.grocery-app.com", "publishableKey": "sb_publishable_staging",
                "supportURL": "https://grocery-app.com/support",
            }
            release = {
                **staging, "environment": "production", "supabaseURL": "https://auth.grocery-app.com",
                "serviceURL": "https://service.grocery-app.com", "publishableKey": "sb_publishable_production",
            }
            (root / "config/staging.json").write_text(json.dumps(staging))
            path = root / "config/release.json"
            path.write_text(json.dumps(release))
            self.assertEqual(load_configuration(root, "Release"), release)
            self.assertEqual(load_configuration(root, "Staging"), staging)
            for key, aliases in {
                "supabaseURL": (staging["supabaseURL"], staging["serviceURL"], "https://STAGING-AUTH.grocery-app.com.:443/subpath"),
                "serviceURL": (staging["serviceURL"], staging["supabaseURL"], "https://Staging-Service.grocery-app.com:443/another-path"),
                "publishableKey": (staging["publishableKey"],),
            }.items():
                for value in aliases:
                    with self.subTest(key=key, value=value):
                        path.write_text(json.dumps({**release, key: value}))
                        with self.assertRaisesRegex(ValueError, key + ".*separate from staging"):
                            load_configuration(root, "Release")
            release["serviceURL"] = "https://staging-service.grocery-app.com:8443"
            path.write_text(json.dumps(release))
            self.assertEqual(load_configuration(root, "Release"), release)
            staging["serviceURL"] = "https://8.8.8.8"
            (root / "config/staging.json").write_text(json.dumps(staging))
            path.write_text(json.dumps({**release, "serviceURL": "https://[::ffff:8.8.8.8]:443"}))
            with self.assertRaisesRegex(ValueError, "serviceURL.*separate from staging"):
                load_configuration(root, "Release")

    def test_release_support_site_fills_only_its_two_pages(self):
        site = "https://customer.grocery-app.com"
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            config = root / "config"
            config.mkdir()
            (config / "public-contact.json").write_text(json.dumps({"releaseSupportPagesOrigin": site}))
            for name in ("Staging", "Debug"):
                pages = compiled_metadata(load_configuration(root, name), name)
                self.assertEqual([pages[key] for key in ("PrivacyPolicyURL", "SupportURL", "SupportPagesOrigin")],
                                 ["", "", ""])
            release = config / "release.json"
            for overrides in ({}, {"privacyPolicyURL": "", "supportURL": "", "householdSubscriptionProductID": "annual"}):
                if overrides:
                    release.write_text(json.dumps(overrides))
                pages = compiled_metadata(load_configuration(root, "Release"), "Release")
                self.assertEqual(pages["PrivacyPolicyURL"], site + "/privacy")
                self.assertEqual(pages["SupportURL"], site + "/support")
                self.assertEqual(pages["SupportPagesOrigin"], site)
                self.assertEqual([pages[key] for key in ("TermsOfUseURL", "HelpURL", "PublicWebsiteURL",
                                                         "HouseholdServiceURL")], ["", "", "", ""])
                require_private_release_metadata(pages)
            override = "https://other.grocery-app.com/help?document=support"
            release.write_text(json.dumps({"supportURL": override}))
            self.assertEqual(load_configuration(root, "Release")["supportURL"], override)
            release.write_text(json.dumps({"publicWebsiteURL": "https://family.grocery-app.com"}))
            pages = compiled_metadata(load_configuration(root, "Release"), "Release")
            self.assertEqual([pages[key] for key in ("PrivacyPolicyURL", "SupportURL")], ["", ""])
            (config / "staging.json").write_text(json.dumps({"serviceURL": site}))
            with self.assertRaisesRegex(ValueError, "separate from staging"):
                load_configuration(root, "Release")

    def test_public_website_is_an_optional_public_https_origin_independent_of_household(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            paths = root / "config"
            paths.mkdir()
            release = paths / "release.json"
            expected = "https://family.grocery-app.com:8443/"
            release.write_text(json.dumps({"publicWebsiteURL": expected}))
            config = load_configuration(root, "Release")
            metadata = compiled_metadata(config, "Release")
            self.assertEqual(build_settings(config, "Release")["RITC_PUBLIC_WEBSITE_URL"], expected)
            self.assertEqual(metadata["PublicWebsiteURL"], expected)
            self.assertEqual(metadata["HouseholdServiceURL"], "")
            self.assertEqual(metadata["HelpURL"], "")
            for invalid in ("http://family.grocery-app.com", expected + "help", expected + "?", expected + "#",
                            "https://speaker@family.grocery-app.com", "https://127.0.0.1", "https://foo.test"):
                with self.subTest(invalid=invalid):
                    release.write_text(json.dumps({"publicWebsiteURL": invalid}))
                    with self.assertRaisesRegex(ValueError, "publicWebsiteURL"):
                        load_configuration(root, "Release")
            release.unlink()
            (paths / "staging.json").write_text(json.dumps({"publicWebsiteURL": "https://family.staging.grocery-app.com"}))
            self.assertEqual(compiled_metadata(load_configuration(root, "Release"), "Release")["PublicWebsiteURL"], "")
            for key in ("publicWebsiteURL", "serviceURL", "helpURL", "supportURL", "privacyPolicyURL"):
                url = "https://FAMILY.staging.grocery-app.com.:443"
                with self.subTest(key=key):
                    release.write_text(json.dumps({key: url}))
                    with self.assertRaisesRegex(ValueError, key + ".*separate from staging"):
                        load_configuration(root, "Release")
            (paths / "staging.json").write_text(json.dumps({"serviceURL": "https://api.staging.grocery-app.com"}))
            release.write_text(json.dumps({"publicWebsiteURL": "https://api.staging.grocery-app.com"}))
            with self.assertRaisesRegex(ValueError, "publicWebsiteURL.*separate from staging"):
                load_configuration(root, "Release")

    def test_release_pages_reject_staging_deployments_even_without_other_release_settings(self):
        with tempfile.TemporaryDirectory() as folder:
            config_dir = Path(folder) / "config"
            config_dir.mkdir()
            staging = {"serviceURL": "https://staging.grocery-app.com", "supabaseURL": "https://8.8.8.8",
                       "supportURL": "https://support.grocery-app.com/contact"}
            (config_dir / "staging.json").write_text(json.dumps(staging))
            release_path = config_dir / "release.json"
            for key in ("privacyPolicyURL", "termsOfUseURL", "supportURL", "helpURL"):
                for url in ("https://STAGING.GROCERY-APP.com.:443/privacy?lang=es#contact",
                            "https://[::ffff:8.8.8.8]/help"):
                    with self.subTest(key=key, url=url):
                        release_path.write_text(json.dumps({key: url}))
                        with self.assertRaisesRegex(ValueError, key + ".*separate from staging"):
                            load_configuration(config_dir.parent, "Release")
            release = {"supportURL": staging["supportURL"], "privacyPolicyURL": "https://ayúda.grocery-app.com/privacy?lang=es"}
            release_path.write_text(json.dumps(release))
            self.assertEqual(load_configuration(config_dir.parent, "Release"), release)

    def test_nonempty_backend_values_must_be_safe_for_the_native_client(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "config").mkdir()
            path = root / "config/staging.json"
            for key, values in {
                "supabaseURL": ("http://auth.grocery-app.com", "https://user:password@auth.grocery-app.com", "https://auth.grocery-app.com:0", "https://faß.de"),
                "serviceURL": ("https://service.grocery-app.com?", "https://service.grocery-app.com#route", "https://%73ervice.grocery-app.com", "https://134744072", "https://0x08080808", "https://8.8.2056"),
                "publishableKey": ("sb_secret_fixture", "eyJfixture.jwt.signature", "sb_publishable_", "sb_publishable_bad\nkey"),
            }.items():
                for value in values:
                    with self.subTest(key=key, value=value):
                        path.write_text(json.dumps({key: value}))
                        with self.assertRaisesRegex(ValueError, key):
                            load_configuration(root, "Staging")
            config = {"supabaseURL": "https://xn--fa-hia.de", "serviceURL": "https://[::1]:8443/api", "publishableKey": "sb_publishable_fixture-1"}
            path.write_text(json.dumps(config))
            self.assertEqual(load_configuration(root, "Staging"), config)

    def test_all_public_fields_reach_build_settings_and_plist_expectations(self):
        config = {key: "value-" + key for _, key, _ in PUBLIC_SETTINGS}
        config["emailOTPEnabled"] = True
        settings = build_settings(config, "Staging")
        metadata = compiled_metadata(config, "Staging")
        for setting, key, info in PUBLIC_SETTINGS:
            self.assertEqual(settings[setting], config[key])
            self.assertEqual(metadata[info], config[key])
        self.assertEqual(settings["RITC_EMAIL_OTP_ENABLED"], "YES")
        self.assertEqual(metadata["RITCEmailOTPEnabled"], "YES")

    def test_config_uses_allowlist_and_never_exports_unrelated_secrets(self):
        config = {"databasePassword": "private", "serviceRoleKey": "private", "publishableKey": "public"}
        self.assertNotIn("private", build_settings(config, "Debug").values())
        self.assertNotIn("private", compiled_metadata(config, "Debug").values())

    def test_https_pages_reject_credentials_placeholders_and_test_hosts(self):
        self.assertTrue(valid_page_url("https://support.grocery-app.com/es/help?language=es#account"))
        for value in ("", "http://support.grocery-app.com", "https://user:secret@support.grocery-app.com", "https://localhost/help", "https://example.com/help", "https://sub.example.org", "https://support.invalid", "https://support.test", "$(RITC_SUPPORT_URL)", " https://support.grocery-app.com", "https://[invalid"):
            with self.subTest(value=value):
                self.assertFalse(valid_page_url(value))

    def test_https_pages_reject_nonpublic_hosts_and_ambiguous_url_syntax(self):
        for value in (
            "https://127.0.0.1/help", "https://127.1/help", "https://[::1]/help", "https://10.0.0.4/privacy",
            "https://[::ffff:127.0.0.1]/help", "https://224.0.0.1/help", "https://staging.local/support",
            "https://example.com./privacy", "https://router.home.arpa/support", "https://intranet/support",
            "https://grocery-app.com:99999/support", "https://grocery-app.com:0/support", "https://grocery-app.com:/support",
            "https://grocery-app.com/te\nrms", "https://grocery-app.com\\bad/support", "https://grocery-app.com/te\u202erms",
            "https://[2606:4700::1111]garbage/support", "https://grocery-app..com/support",
            "https://[fec0::1]/help", "https://[4000::1]/help", "https://[3fff::1]/help",
            "https://192.0.0.8/help", "https://192.88.99.2/help", "https://[64:ff9b::7f00:1]/help",
        ):
            with self.subTest(value=value):
                self.assertFalse(valid_page_url(value))
        for value in (
            "HTTPS://support.grocery-app.com.:8443/es/help?language=es#account",
            "https://ayúda.grocery-app.com/privacidad", "https://[2606:4700::1111]/support",
            "https://8.8.8.8/help", "https://[::ffff:8.8.8.8]/help",
            "https://192.0.0.9/help", "https://[2001:3::1]/help", "https://[64:ff9b::808:808]/help",
        ):
            with self.subTest(value=value):
                self.assertTrue(valid_page_url(value))

    def test_user_supplied_public_contact_reaches_all_environments_without_staging_fallback(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "config").mkdir()
            (root / "config/public-contact.json").write_text(json.dumps({"supportEmail": "hello@roominthecart.com", "operatorName": "Venture House Group LLC", "secret": "not-exported"}))
            for name in ("Debug", "Staging", "Release"):
                config = load_configuration(root, name)
                self.assertEqual(config, {"supportEmail": "hello@roominthecart.com", "operatorName": "Venture House Group LLC"})
                self.assertEqual(compiled_metadata(config, name)["SupportEmail"], "hello@roominthecart.com")
                self.assertEqual(compiled_metadata(config, name)["OperatorName"], "Venture House Group LLC")
                self.assertEqual(compiled_metadata(config, name)["HouseholdServiceURL"], "")

    def test_support_email_rejects_headers_queries_and_encoded_newlines(self):
        self.assertTrue(valid_support_email("hello@roominthecart.com"))
        for value in ("hello@roominthecart.com\nBcc:other@roominthecart.com", "hello@roominthecart.com?subject=hello", "hello%0d%0a@roominthecart.com", "mailto:hello@roominthecart.com", "hello@roominthecart.com#body", " hello@roominthecart.com", "hello..other@roominthecart.com", "hello@-roominthecart.com", "hello@roominthecart..com", "hello@roominthecart.com\r"):
            with self.subTest(value=value):
                self.assertFalse(valid_support_email(value))

    def test_operator_name_preserves_supplied_literal_and_rejects_controls(self):
        self.assertTrue(valid_operator_name("Venture House Group LLC"))
        for value in (None, "", " Venture House Group LLC", "Venture House Group LLC ", "Venture\nHouse Group LLC", "Venture\tHouse Group LLC", "Venture\x00House Group LLC", "Venture\u202eHouse Group LLC", "Venture\u2028House Group LLC", "$(OPERATOR_NAME)", "a" * 301):
            with self.subTest(value=value):
                self.assertFalse(valid_operator_name(value))

    def test_wrong_environment_and_nonliteral_values_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "config").mkdir()
            path = root / "config/release.json"
            for config in ({"environment": "staging"}, {"supportURL": "https://support.invalid"}, {"privacyPolicyURL": "$(PRIVACY_URL)"}, {"emailOTPEnabled": "false"}, {"householdSubscriptionProductID": "product annual"}, {"termsOfUseURL": 42}, {"operatorName": "Venture\nHouse Group LLC"}):
                with self.subTest(config=config):
                    path.write_text(json.dumps(config))
                    with self.assertRaises(ValueError):
                        load_configuration(root, "Release")

    def test_local_storekit_fixture_can_be_selected_in_debug_configuration(self):
        fixture = Path(__file__).resolve().parents[1] / "ios/Features/Membership/HouseholdLocalTesting.storekit"
        product = json.loads(fixture.read_text())["subscriptionGroups"][0]["subscriptions"][0]["productID"]
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "config").mkdir()
            (root / "config/staging.json").write_text(json.dumps({"householdSubscriptionProductID": product}))
            info = compiled_metadata(load_configuration(root, "Debug"), "Debug")
            self.assertEqual(info["HouseholdSubscriptionProductID"], "local.testing.household.annual")

    def test_explicit_release_file_and_metadata_gate(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "config").mkdir()
            config = {"environment": "production", "householdSubscriptionProductID": "com.grocery-app.household.annual", "privacyPolicyURL": "https://grocery-app.com/privacy", "termsOfUseURL": "https://grocery-app.com/terms", "supportURL": "https://grocery-app.com/support"}
            config.update(emailOTPEnabled=True, supabaseURL="https://identity.grocery-app.com", publishableKey="sb_publishable_release",
                          serviceURL="https://api.grocery-app.com")
            (root / "config/release.json").write_text(json.dumps(config))
            info = compiled_metadata(load_configuration(root, "Release"), "Release")
            require_release_metadata(info)
            for key in ("SupabaseProjectURL", "SupabasePublishableKey", "HouseholdServiceURL"):
                with self.subTest(missing=key), self.assertRaisesRegex(ValueError, key):
                    require_release_metadata(dict(info, **{key: ""}))
            for key in ("SupabaseProjectURL", "HouseholdServiceURL"):
                with self.subTest(nonpublic=key), self.assertRaisesRegex(ValueError, key):
                    require_release_metadata(dict(info, **{key: "https://127.0.0.1"}))
            for identifier in ("A.1_-", "X" * 100):
                with self.subTest(identifier=identifier):
                    (root / "config/release.json").write_text(json.dumps(dict(config, householdSubscriptionProductID=identifier)))
                    compiled = compiled_metadata(load_configuration(root, "Release"), "Release")
                    self.assertEqual(compiled["HouseholdSubscriptionProductID"], identifier)
                    require_release_metadata(compiled)
            for identifier in ("local.testing.household.annual", "annual/household", "X" * 101, "annual\x01"):
                with self.subTest(identifier=identifier):
                    (root / "config/release.json").write_text(json.dumps(dict(config, householdSubscriptionProductID=identifier)))
                    with self.assertRaisesRegex(ValueError, "householdSubscriptionProductID"):
                        load_configuration(root, "Release")
                    with self.assertRaisesRegex(ValueError, "HouseholdSubscriptionProductID"):
                        require_release_metadata(dict(info, HouseholdSubscriptionProductID=identifier))
            info["SupportURL"] = ""
            with self.assertRaisesRegex(ValueError, "SupportURL"):
                require_release_metadata(info)
            info["SupportURL"] = "https://support.invalid"
            with self.assertRaisesRegex(ValueError, "SupportURL"):
                require_release_metadata(info)
            info["SupportURL"] = "https://127.0.0.1/support"
            with self.assertRaisesRegex(ValueError, "SupportURL"):
                require_release_metadata(info)


class BuiltAppVerificationTests(unittest.TestCase):
    root = Path(__file__).resolve().parents[1]

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name)
        self.app = self.make_app("Release", "dev.roominthecart.app", "roominthecart", "iPhoneOS")
        self.widget = self.app / "PlugIns/RoomInTheCartWidget.appex"
        self.share = self.app / "PlugIns/RoomInTheCartShare.appex"

    def make_app(self, configuration, bundle_id, scheme, platform):
        app = self.path / configuration / "RoomInTheCart.app"
        widget_group = f"group.{bundle_id}.widget"
        share_group = f"group.{bundle_id}.share-inbox"
        purpose = {key: "Permission purpose" for key in (
            "NSFaceIDUsageDescription", "NSCameraUsageDescription", "NSRemindersFullAccessUsageDescription",
            "NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription", "NSCalendarsFullAccessUsageDescription",
        )}
        common = {"CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "1",
                  "CFBundleSupportedPlatforms": [platform], "UIDeviceFamily": [1], "MinimumOSVersion": "17.0"}
        bundles = {
            app: {
                **compiled_metadata(load_configuration(self.root, configuration), configuration),
                **purpose,
                "CFBundleIdentifier": bundle_id,
                "CFBundleIcons": {"CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon"}},
                "CFBundleURLTypes": [{"CFBundleTypeRole": "Editor", "CFBundleURLName": bundle_id + ".surface",
                                      "CFBundleURLSchemes": [scheme]}],
                "RITCWidgetAppGroup": widget_group,
                "RITCShareInboxAppGroup": share_group,
                "RITCSurfaceURLScheme": scheme,
            },
            app / "PlugIns/RoomInTheCartWidget.appex": {
                "CFBundleIdentifier": bundle_id + ".widget", "CFBundleDisplayName": "Widget",
                "RITCWidgetAppGroup": widget_group, "RITCSurfaceURLScheme": scheme,
                "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
            },
            app / "PlugIns/RoomInTheCartShare.appex": {
                "CFBundleIdentifier": bundle_id + ".share", "CFBundleDisplayName": "Share",
                "RITCShareInboxAppGroup": share_group,
                "NSExtension": {"NSExtensionPointIdentifier": "com.apple.share-services",
                                "NSExtensionAttributes": {"NSExtensionActivationRule": SHARE_ACTIVATION_RULE}},
            },
        }
        for bundle, metadata in bundles.items():
            bundle.mkdir(parents=True)
            executable = bundle / bundle.stem
            executable.write_bytes(b"fixture executable")
            executable.chmod(0o755)
            (bundle / "Info.plist").write_bytes(plistlib.dumps({
                **common, **metadata, "CFBundleExecutable": bundle.stem,
            }))
        for folder in ("Widget", "Share"):
            extension = app / "PlugIns" / f"RoomInTheCart{folder}.appex"
            shutil.copyfile(self.root / "ios/Extensions" / folder / "PrivacyInfo.xcprivacy",
                            extension / "PrivacyInfo.xcprivacy")
        (app / "Assets.car").write_bytes(b"fixture asset catalog")
        profile = privacy_manifest_profile(bundles[app])
        shutil.copyfile(self.root / "ios/Resources/Privacy" / profile / "PrivacyInfo.xcprivacy", app / "PrivacyInfo.xcprivacy")
        for language in ("en", "es"):
            localized = app / f"{language}.lproj"
            localized.mkdir()
            (localized / "InfoPlist.strings").write_bytes(plistlib.dumps(purpose))
        return app

    def expect_plist_rejected(self, bundle, changes, message):
        plist = bundle / "Info.plist"
        original = plist.read_bytes()
        try:
            plist.write_bytes(plistlib.dumps({**plistlib.loads(original), **changes}))
            with self.assertRaisesRegex(ValueError, message):
                verify_built_app(self.app, "Release")
        finally:
            plist.write_bytes(original)

    def test_valid_release_staging_and_debug_test_host(self):
        verify_built_app(self.app, "Release")
        staging = self.make_app("Staging", "dev.roominthecart.app.staging", "roominthecart-staging", "iPhoneOS")
        verify_built_app(staging, "Staging")
        debug = self.make_app("Debug", "dev.roominthecart.app.debug", "roominthecart-debug", "iPhoneSimulator")
        (debug / "PlugIns/RoomInTheCartTests.xctest").mkdir()
        verify_built_app(debug, "Debug")

    def test_private_release_verifies_native_help_pages_in_compiled_bundle(self):
        release = {"regionalAgeCheckEnabled": True, "householdSubscriptionProductID": "com.grocery-app.annual",
                   "supabaseURL": "https://identity.grocery-app.com", "publishableKey": "sb_publishable_review"}
        site = "https://grocery-app.com"
        for pages in ({"supportURL": site + "/contact", "privacyPolicyURL": site + "/policy"},
                      {"publicWebsiteURL": site + "/"},
                      {"publicWebsiteURL": site, "supportURL": "https://contact.grocery-app.com/help"}):
            with self.subTest(pages=pages):
                config = {**release, **pages}
                plist = self.app / "Info.plist"
                info = {**plistlib.loads(plist.read_bytes()), **compiled_metadata(config, "Release")}
                plist.write_bytes(plistlib.dumps(info))
                with patch("check_built_app.load_configuration", return_value=config):
                    verify_built_app(self.app, "Release", require_private_metadata=True)

    def test_private_release_rejects_unavailable_pages_and_connected_access(self):
        site = "https://grocery-app.com"
        base = compiled_metadata({"publicWebsiteURL": site}, "Release")
        for change, error in (
            ({"RITCBuildEnvironment": "Staging"}, "Release build"),
            ({"PublicWebsiteURL": "", "SupportEmail": "hello@grocery-app.com"}, "PrivacyPolicyURL, SupportURL"),
            ({"PublicWebsiteURL": "", "PrivacyPolicyURL": site + "/policy",
              "HouseholdServiceURL": site}, "SupportURL"),
            ({"PrivacyPolicyURL": "http://grocery-app.com/privacy"}, "PrivacyPolicyURL"),
            ({"SupportURL": "https://localhost/support"}, "SupportURL"),
            ({"PublicWebsiteURL": site + "/help"}, "PublicWebsiteURL"),
            ({"PublicWebsiteURL": site + "/?lang=en"}, "PublicWebsiteURL"),
            ({"RITCEmailOTPEnabled": "YES"}, "email sign-in"),
            ({"HouseholdServiceURL": site, "SupabaseProjectURL": "https://identity.grocery-app.com",
              "SupabasePublishableKey": "sb_publishable_review"}, "connected household"),
        ):
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, error):
                require_private_release_metadata({**base, **change})

    def test_private_release_cli_is_release_only_and_exclusive(self):
        command = [sys.executable, str(self.root / "scripts/check_built_app.py"), str(self.app),
                   "--require-private-release-metadata", "--configuration"]
        for args, message in ((["Staging"], "requires --configuration Release"),
                              (["Release", "--require-release-metadata"], "not allowed with argument")):
            with self.subTest(args=args):
                result = subprocess.run(command + args, capture_output=True, text=True)
                self.assertEqual(result.returncode, 2)
                self.assertIn(message, result.stderr)

    def test_rejects_swapped_privacy_manifests(self):
        staging = self.make_app("Staging", "dev.roominthecart.app.staging", "roominthecart-staging", "iPhoneOS")
        private = self.app / "PrivacyInfo.xcprivacy"
        connected = staging / "PrivacyInfo.xcprivacy"
        private_bytes, connected_bytes = private.read_bytes(), connected.read_bytes()
        self.assertNotEqual(private_bytes, connected_bytes)
        private.write_bytes(connected_bytes)
        connected.write_bytes(private_bytes)
        for bundle, name in ((self.app, "Release"), (staging, "Staging")):
            with self.subTest(configuration=name), self.assertRaisesRegex(ValueError, "differs from the reviewed source"):
                verify_built_app(bundle, name)

    def test_source_validator_rejects_wrong_purposes_links_and_required_reasons(self):
        from check_privacy_manifests import verify_app_privacy_manifests
        fixtures = self.path / "manifest-fixtures"
        shutil.copytree(self.root / "ios/Resources/Privacy", fixtures / "Resources/Privacy")
        for profile in ("Private", "Connected"):
            source = fixtures / "Resources/Privacy" / profile / "PrivacyInfo.xcprivacy"
            original = source.read_bytes()
            for field in ("purpose", "linked", "reason"):
                with self.subTest(profile=profile, field=field):
                    manifest = plistlib.loads(original)
                    barcode = next(r for r in manifest["NSPrivacyCollectedDataTypes"]
                                   if r["NSPrivacyCollectedDataType"] == "NSPrivacyCollectedDataTypeSearchHistory")
                    if field == "purpose":
                        barcode["NSPrivacyCollectedDataTypePurposes"] = ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]
                    elif field == "linked":
                        barcode["NSPrivacyCollectedDataTypeLinked"] = False
                    else:
                        manifest["NSPrivacyAccessedAPITypes"][0]["NSPrivacyAccessedAPITypeReasons"] = []
                    source.write_bytes(plistlib.dumps(manifest))
                    with self.assertRaisesRegex(ValueError, profile + ":"):
                        verify_app_privacy_manifests(fixtures)
                    source.write_bytes(original)

    def test_checks_each_extension_privacy_manifest(self):
        for extension in (self.widget, self.share):
            with self.subTest(bundle=extension.name):
                manifest = extension / "PrivacyInfo.xcprivacy"
                original = manifest.read_bytes()
                manifest.unlink()
                with self.assertRaisesRegex(ValueError, f"Missing privacy manifest in {extension.name}"):
                    verify_built_app(self.app, "Release")
                shutil.copyfile(self.app / manifest.name, manifest)
                with self.assertRaisesRegex(ValueError, "differs from the reviewed source"):
                    verify_built_app(self.app, "Release")
                manifest.write_bytes(original)

    def test_rejects_loose_shopper_and_local_purchase_fixtures_in_distributed_bundles(self):
        staging = self.make_app("Staging", "dev.roominthecart.app.staging", "roominthecart-staging", "iPhoneOS")
        for app, configuration in ((self.app, "Release"), (staging, "Staging")):
            for resource in ("SharedFallbackShop.json", "ReleaseLedger500.txt", "Local.storekit"):
                with self.subTest(configuration=configuration, resource=resource):
                    path = app / "PlugIns/RoomInTheCartShare.appex" / resource
                    path.write_text("test-only input")
                    with self.assertRaisesRegex(ValueError, "Test resource embedded"):
                        verify_built_app(app, configuration)
                    path.unlink()
            verify_built_app(app, configuration)

    def test_rejects_incorrect_device_family_floor_and_platform(self):
        for bundle in (self.app, self.widget, self.share):
            with self.subTest(bundle=bundle.name):
                self.expect_plist_rejected(bundle, {"UIDeviceFamily": [1, 2]}, "must target iPhone only")
                self.expect_plist_rejected(bundle, {"MinimumOSVersion": "18.0"}, "must support iOS 17.0")
                self.expect_plist_rejected(bundle, {"CFBundleSupportedPlatforms": ["MacOSX"]}, "must be built for iPhone")
        self.expect_plist_rejected(self.share, {"CFBundleSupportedPlatforms": ["iPhoneSimulator"]}, "platform mismatch")

    def test_eventkit_prompts_require_compiled_and_localized_purposes(self):
        for key in ("NSRemindersFullAccessUsageDescription", "NSCalendarsFullAccessUsageDescription"):
            with self.subTest(key=key):
                self.check_eventkit_purpose(key)

    def check_eventkit_purpose(self, key):
        self.expect_plist_rejected(self.app, {key: ""}, "Missing compiled permission purpose: " + key)
        for language in ("en", "es"):
            with self.subTest(language=language):
                catalog = self.app / f"{language}.lproj/InfoPlist.strings"
                original = catalog.read_bytes()
                values = plistlib.loads(original)
                del values[key]
                catalog.write_bytes(plistlib.dumps(values))
                with self.assertRaisesRegex(ValueError, f"Missing {language} permission purpose: {key}"):
                    verify_built_app(self.app, "Release")
                catalog.write_bytes(original)

    def test_distribution_entitlements_must_carry_only_the_products_own_groups(self):
        team, bundle_id = "SP7Z9RNC76", "dev.roominthecart.app.widget"
        widget, share = "group.dev.roominthecart.app.widget", "group.dev.roominthecart.app.share-inbox"
        values = {"application-identifier": f"{team}.{bundle_id}", "com.apple.developer.team-identifier": team,
                  "com.apple.developer.default-data-protection": "NSFileProtectionComplete",
                  "com.apple.security.application-groups": [widget], "get-task-allow": False}
        verify_distribution_entitlements(values, bundle_id, team, [widget])
        age_key = "com.apple.developer.declared-age-range"
        with self.assertRaisesRegex(ValueError, "Wrong Declared Age Range entitlement"):
            verify_distribution_entitlements(values, bundle_id, team, [widget], regional_age_check=True)
        enabled = {**values, age_key: True}
        verify_distribution_entitlements(enabled, bundle_id, team, [widget], regional_age_check=True)
        with self.assertRaisesRegex(ValueError, "Wrong Declared Age Range entitlement"):
            verify_distribution_entitlements(enabled, bundle_id, team, [widget], regional_age_check=False)
        for key, replacement, message in (
            ("com.apple.security.application-groups", None, "Wrong signed App Groups"),
            ("com.apple.security.application-groups", [widget, share], "Wrong signed App Groups"),
            ("com.apple.developer.default-data-protection", None, "Missing complete data protection"),
            ("com.apple.developer.team-identifier", "OTHER", "Wrong signing team"),
            ("application-identifier", f"{team}.dev.roominthecart.app", "Wrong signed app identifier"),
            ("get-task-allow", True, "Debugging enabled"),
        ):
            with self.subTest(key=key, replacement=replacement), self.assertRaisesRegex(ValueError, message):
                verify_distribution_entitlements({**values, key: replacement}, bundle_id, team, [widget])

    def test_rejects_missing_executables_and_assets_even_with_python_optimization(self):
        for executable in (self.app / "RoomInTheCart", self.widget / "RoomInTheCartWidget",
                           self.share / "RoomInTheCartShare"):
            with self.subTest(executable=executable.name):
                executable.chmod(0o644)
                with self.assertRaisesRegex(ValueError, "Missing or nonexecutable bundle executable"):
                    verify_built_app(self.app, "Release")
                executable.chmod(0o755)
        (self.app / "Assets.car").unlink()
        result = subprocess.run([sys.executable, "-B", "-O", str(self.root / "scripts/check_built_app.py"),
                                 str(self.app), "--configuration", "Release"], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Missing compiled asset catalog", result.stderr)

    def test_rejects_release_url_scheme_and_group_from_another_environment(self):
        self.expect_plist_rejected(self.app, {"RITCSurfaceURLScheme": "roominthecart-debug"}, "Wrong app URL scheme")
        self.expect_plist_rejected(self.app, {"CFBundleURLTypes": [{
            "CFBundleTypeRole": "Editor", "CFBundleURLName": "dev.roominthecart.app.surface",
            "CFBundleURLSchemes": ["roominthecart", "roominthecart-debug"],
        }]}, "Wrong app URL scheme registration")
        self.expect_plist_rejected(self.widget, {"RITCSurfaceURLScheme": "roominthecart-debug"}, "Wrong Widget extension URL scheme")
        self.expect_plist_rejected(self.widget, {"RITCShareInboxAppGroup": "group.dev.roominthecart.app.share-inbox"},
                                   "Widget extension received another surface's container")
        # Agreement between the host and its extension is insufficient if both use the wrong group.
        key = "RITCWidgetAppGroup"
        wrong_group = "group.dev.roominthecart.app.debug.widget"
        widget_info = self.widget / "Info.plist"
        widget_info.write_bytes(plistlib.dumps({**plistlib.loads(widget_info.read_bytes()), key: wrong_group}))
        self.expect_plist_rejected(self.app, {key: wrong_group}, "Wrong app container")
        with self.assertRaisesRegex(ValueError, "Wrong Widget extension container"):
            verify_built_app(self.app, "Release")

    def test_rejects_incompatible_extension_version_and_overbroad_share_activation(self):
        self.expect_plist_rejected(self.widget, {"CFBundleShortVersionString": "0.2.0"}, "Widget extension version mismatch")
        self.expect_plist_rejected(self.share, {"CFBundleVersion": "999"}, "Share extension version mismatch")
        for rule in ("TRUEPREDICATE", {"NSExtensionActivationSupportsText": True,
                                       "NSExtensionActivationSupportsImageWithMaxCount": 1},
                     {"NSExtensionActivationSupportsText": True, "NSExtensionActivationSupportsWebURLWithMaxCount": 2}):
            with self.subTest(rule=rule):
                self.expect_plist_rejected(self.share, {"NSExtension": {
                    "NSExtensionPointIdentifier": "com.apple.share-services",
                    "NSExtensionAttributes": {"NSExtensionActivationRule": rule},
                }}, "Share extension must accept supported receipt files, selected text and one web URL")

    def test_rejects_test_bundles_in_release_including_the_known_debug_unit_bundle(self):
        for bundle in (self.app / "PlugIns/RoomInTheCartTests.xctest", self.share / "LeakedFixture.xctest"):
            with self.subTest(bundle=bundle.name):
                bundle.mkdir()
                with self.assertRaisesRegex(ValueError, "Unexpected test bundle"):
                    verify_built_app(self.app, "Release")
                bundle.rmdir()

    def test_rejects_unreviewed_extensions_including_nested_copies(self):
        for path in (self.app / "PlugIns/Extra.appex", self.widget / self.share.name):
            with self.subTest(bundle=path):
                shutil.copytree(self.share, path)
                with self.assertRaisesRegex(ValueError, "Unexpected embedded extension"):
                    verify_built_app(self.app, "Release")
                shutil.rmtree(path)


if __name__ == "__main__":
    unittest.main()
