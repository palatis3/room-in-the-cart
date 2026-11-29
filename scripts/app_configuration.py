"""Public native build configuration. Never read deployment secrets here."""
import ipaddress
import json
import re
import unicodedata
from urllib.parse import urlsplit

PUBLIC_SETTINGS = (
    ("RITC_SUPABASE_URL", "supabaseURL", "SupabaseProjectURL"),
    ("RITC_SUPABASE_PUBLISHABLE_KEY", "publishableKey", "SupabasePublishableKey"),
    ("RITC_SERVICE_URL", "serviceURL", "HouseholdServiceURL"),
    ("RITC_HOUSEHOLD_SUBSCRIPTION_PRODUCT_ID", "householdSubscriptionProductID", "HouseholdSubscriptionProductID"),
    ("RITC_PRIVACY_POLICY_URL", "privacyPolicyURL", "PrivacyPolicyURL"),
    ("RITC_TERMS_OF_USE_URL", "termsOfUseURL", "TermsOfUseURL"),
    ("RITC_SUPPORT_URL", "supportURL", "SupportURL"),
    ("RITC_SUPPORT_EMAIL", "supportEmail", "SupportEmail"),
    ("RITC_OPERATOR_NAME", "operatorName", "OperatorName"),
    ("RITC_HELP_URL", "helpURL", "HelpURL"),
    ("RITC_PUBLIC_WEBSITE_URL", "publicWebsiteURL", "PublicWebsiteURL"),
    ("RITC_SUPPORT_PAGES_ORIGIN", "supportPagesOrigin", "SupportPagesOrigin"),
)
PAGE_KEYS = {"privacyPolicyURL", "termsOfUseURL", "supportURL", "helpURL", "publicWebsiteURL", "supportPagesOrigin"}
BACKEND_URL_KEYS = ("supabaseURL", "serviceURL")
HTTPS_AUTHORITY = re.compile(r"(?:\[[0-9a-fA-F:.]+\]|[^:\[\]]+)(?::[0-9]+)?")
DNS_LABEL = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")
PRODUCT_ID = re.compile(r"[A-Za-z0-9._-]{1,100}")
LOCAL_STOREKIT_PRODUCT_ID = "local.testing.household.annual"
RELEASE_URLS = ("PrivacyPolicyURL", "TermsOfUseURL", "SupportURL", "SupabaseProjectURL", "HouseholdServiceURL")
RELEASE_METADATA = ("HouseholdSubscriptionProductID", "SupabasePublishableKey", *RELEASE_URLS)
NONPUBLIC_PAGE_DOMAINS = ("alt", "arpa", "example", "example.com", "example.net", "example.org",
                          "internal", "invalid", "local", "localhost", "onion", "test")
IPV4_PROTOCOL_ADDRESSES = ipaddress.ip_network("192.0.0.0/24")
IPV4_PUBLIC_EXCEPTIONS = {ipaddress.ip_address("192.0.0.9"), ipaddress.ip_address("192.0.0.10")}
IPV4_RETIRED_RELAY = ipaddress.ip_network("192.88.99.0/24")
IPV6_PUBLIC_UNICAST = ipaddress.ip_network("2000::/3")
IPV6_PROTOCOL_ADDRESSES = ipaddress.ip_network("2001::/23")
IPV6_PUBLIC_EXCEPTIONS = tuple(map(ipaddress.ip_network, (
    "2001:1::1/128", "2001:1::2/128", "2001:1::3/128", "2001:3::/32", "2001:4:112::/48",
    "2001:20::/28", "2001:30::/28",
)))
IPV6_SPECIAL_NONPUBLIC = tuple(map(ipaddress.ip_network, ("2002::/16", "3fff::/20")))
IPV6_TRANSLATION_PREFIX = ipaddress.ip_network("64:ff9b::/96")


def valid_operator_name(value):
    return (isinstance(value, str) and bool(value) and value == value.strip()
            and len(value.encode("utf-8")) <= 300 and "$(" not in value
            and not any(unicodedata.category(char) in ("Cc", "Cf", "Zl", "Zp") for char in value))


def valid_support_email(value):
    if not isinstance(value, str) or len(value) > 254:
        return False
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._+-]*@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+", value):
        return False
    local, domain = value.split("@")
    return len(local) <= 64 and not local.endswith(".") and ".." not in local and all(len(label) <= 63 for label in domain.split("."))


def valid_page_address(address):
    # macOS system Python and CI can have different ipaddress registry data.
    if isinstance(address, ipaddress.IPv6Address):
        if address.ipv4_mapped is not None:
            address = address.ipv4_mapped
        elif address in IPV6_TRANSLATION_PREFIX:
            address = ipaddress.IPv4Address(int(address) & 0xffffffff)
        else:
            if address in IPV6_PROTOCOL_ADDRESSES:
                return any(address in network for network in IPV6_PUBLIC_EXCEPTIONS)
            return (address in IPV6_PUBLIC_UNICAST and address.is_global
                    and not any(address in network for network in IPV6_SPECIAL_NONPUBLIC))
    if address in IPV4_PROTOCOL_ADDRESSES:
        return address in IPV4_PUBLIC_EXCEPTIONS
    return address.is_global and not address.is_multicast and address not in IPV4_RETIRED_RELAY


def valid_page_url(value):
    if not isinstance(value, str) or not value or "$(" in value or "\\" in value:
        return False
    if any(char.isspace() or unicodedata.category(char) in ("Cc", "Cf") for char in value):
        return False
    try:
        url = urlsplit(value)
        if url.scheme != "https" or url.username is not None or url.password is not None:
            return False
        if not HTTPS_AUTHORITY.fullmatch(url.netloc) or url.port == 0:
            return False
        host = (url.hostname or "").encode("idna").decode("ascii").lower().removesuffix(".")
    except ValueError:
        return False
    if any(host == domain or host.endswith("." + domain) for domain in NONPUBLIC_PAGE_DOMAINS):
        return False
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        labels = host.split(".")
        return (len(labels) > 1 and len(host) <= 253 and labels[-1][:1].isalpha()
                and all(DNS_LABEL.fullmatch(label) for label in labels))
    return valid_page_address(address)


def is_origin_only(value):
    return urlsplit(value).path in ("", "/") and "?" not in value and "#" not in value


def normalized_origin(url):
    host = url.hostname.encode("idna").decode("ascii").lower().removesuffix(".")
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        return host, url.port or 443
    if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped is not None:
        address = address.ipv4_mapped
    return address.compressed, url.port or 443


def backend_origin(value):
    if any(char.isspace() or unicodedata.category(char) in ("Cc", "Cf") for char in value):
        raise ValueError("Invalid HTTPS endpoint")
    url = urlsplit(value)
    if (url.scheme != "https" or not url.hostname or url.username is not None
            or any(char in value for char in "\\?#") or "%" in url.netloc or not url.netloc.isascii()
            or not HTTPS_AUTHORITY.fullmatch(url.netloc) or url.port == 0):
        raise ValueError("Invalid HTTPS endpoint")
    host = url.hostname.lower().removesuffix(".")
    try:
        ipaddress.ip_address(host)
    except ValueError:
        labels = host.split(".")
        # Use ASCII DNS labels, including punycode, and reject ambiguous IPv4 spellings.
        if (len(host) > 253 or not all(DNS_LABEL.fullmatch(label) for label in labels)
                or re.fullmatch(r"(?:[0-9]+|0x[0-9a-f]*)", labels[-1])):
            raise ValueError("Invalid HTTPS endpoint") from None
    return normalized_origin(url)


def load_configuration(root, name):
    if name not in ("Debug", "Staging", "Release"):
        raise ValueError("Unknown native build configuration")
    # A Release build must never inherit the staging service, public key or URLs.
    path = root / "config" / ("release.json" if name == "Release" else "staging.json")
    config = json.loads(path.read_text()) if path.exists() else {}
    return resolve_configuration(root, name, config)


def resolve_configuration(root, name, supplied):
    if not isinstance(supplied, dict):
        raise ValueError("Native configuration must contain a JSON object")
    config = supplied.copy()
    path = root / "config" / ("release.json" if name == "Release" else "staging.json")
    contact_path = root / "config/public-contact.json"
    contact = json.loads(contact_path.read_text()) if contact_path.exists() else {}
    if not isinstance(contact, dict):
        raise ValueError("public-contact.json must contain a JSON object")
    for key in ("supportEmail", "operatorName"):
        if key not in config and key in contact:
            config[key] = contact[key]
    if name == "Release" and "releaseSupportPagesOrigin" in contact:
        # This small site publishes only the policy and support pages. A separately
        # configured full website keeps its own native page fallbacks.
        origin = contact["releaseSupportPagesOrigin"]
        if not valid_page_url(origin) or not is_origin_only(origin):
            raise ValueError("releaseSupportPagesOrigin must be a public HTTPS origin")
        config["supportPagesOrigin"] = origin
        if not config.get("publicWebsiteURL"):
            for key, route in (("privacyPolicyURL", "/privacy"), ("supportURL", "/support")):
                if config.get(key, "") == "":
                    config[key] = origin.rstrip("/") + route
    expected_environment = "production" if name == "Release" else "staging"
    if config.get("environment", expected_environment) != expected_environment:
        raise ValueError(f"{path.name} must identify the {expected_environment} environment")
    for key in ("emailOTPEnabled", "regionalAgeCheckEnabled"):
        if key in config and not isinstance(config[key], bool):
            raise ValueError(f"{key} must be a JSON boolean")
    origins = {}
    for _, key, _ in PUBLIC_SETTINGS:
        value = config.get(key, "")
        if not isinstance(value, str) or value != value.strip() or "$(" in value:
            raise ValueError(f"{key} must be a literal public string without surrounding whitespace")
        if value and key in PAGE_KEYS:
            if not valid_page_url(value):
                raise ValueError(f"{key} must be an operator-owned HTTPS page, without credentials or a test/example host")
            url = urlsplit(value)
            if key in ("publicWebsiteURL", "supportPagesOrigin") and not is_origin_only(value):
                raise ValueError(f"{key} must be the public HTTPS origin, without a path, query or fragment")
            origins[key] = normalized_origin(url)
        if value and key in BACKEND_URL_KEYS:
            try:
                origins[key] = backend_origin(value)
            except ValueError:
                raise ValueError(f"{key} must be an HTTPS endpoint with an ASCII hostname or IP and no credentials, query or fragment") from None
        if value and key == "publishableKey" and not re.fullmatch(r"sb_publishable_[A-Za-z0-9_-]+", value):
            raise ValueError("publishableKey must be a Supabase sb_publishable_ client key")
        if key == "householdSubscriptionProductID" and value and not PRODUCT_ID.fullmatch(value):
            raise ValueError("householdSubscriptionProductID must contain 1–100 letters, digits, periods, underscores or hyphens")
        if name == "Release" and key == "householdSubscriptionProductID" and value == LOCAL_STOREKIT_PRODUCT_ID:
            raise ValueError("Release householdSubscriptionProductID must not use the local StoreKit fixture")
        if key == "supportEmail" and value and not valid_support_email(value):
            raise ValueError("supportEmail must be a bare address without headers, query, whitespace or encoded characters")
        if key == "operatorName" and value and not valid_operator_name(value):
            raise ValueError("operatorName must be a bounded literal name without control or format characters")
    if name == "Release" and (origins or config.get("publishableKey")):
        staging = load_configuration(root, "Staging")
        staging_origins = {backend_origin(staging[key]) for key in BACKEND_URL_KEYS if staging.get(key)}
        if staging.get("publicWebsiteURL"):
            staging_origins.add(normalized_origin(urlsplit(staging["publicWebsiteURL"])))
        for key, origin in origins.items():
            if origin in staging_origins:
                raise ValueError(f"release.json {key} must use an origin separate from staging")
        if config.get("publishableKey") and config["publishableKey"] == staging.get("publishableKey"):
            raise ValueError("release.json publishableKey must be separate from staging")
    return config


def build_settings(config, name):
    return {
        **{setting: config.get(key, "") for setting, key, _ in PUBLIC_SETTINGS},
        "RITC_EMAIL_OTP_ENABLED": "YES" if config.get("emailOTPEnabled") is True else "NO",
        "RITC_REGIONAL_AGE_CHECK_ENABLED": "YES" if config.get("regionalAgeCheckEnabled") is True else "NO",
        "RITC_BUILD_ENVIRONMENT": name,
    }


def compiled_metadata(config, name):
    return {
        **{info_key: config.get(key, "") for _, key, info_key in PUBLIC_SETTINGS},
        "RITCEmailOTPEnabled": "YES" if config.get("emailOTPEnabled") is True else "NO",
        "RITCRegionalAgeCheckEnabled": "YES" if config.get("regionalAgeCheckEnabled") is True else "NO",
        "RITCBuildEnvironment": name,
    }


def require_release_metadata(info):
    missing = [key for key in RELEASE_METADATA if not info.get(key)]
    if missing:
        raise ValueError("Release metadata is incomplete: " + ", ".join(missing))
    if info.get("RITCEmailOTPEnabled") != "YES":
        raise ValueError("Production email sign-in is disabled. Verify code delivery, then set emailOTPEnabled to true in release.json.")
    product_id = info["HouseholdSubscriptionProductID"]
    if not isinstance(product_id, str) or not PRODUCT_ID.fullmatch(product_id) or product_id == LOCAL_STOREKIT_PRODUCT_ID:
        raise ValueError("Release metadata has an invalid HouseholdSubscriptionProductID")
    for key in RELEASE_URLS:
        if not valid_page_url(info[key]):
            raise ValueError(f"Release metadata has an invalid {key}")


def household_access_configured(info):
    # An existing account can connect even when requesting new email codes is disabled.
    return all(info.get(key) for key in ("HouseholdServiceURL", "SupabaseProjectURL", "SupabasePublishableKey"))


def privacy_manifest_profile(info):
    if (info.get("RITCBuildEnvironment") == "Release" and info.get("RITCEmailOTPEnabled") == "NO"
            and not household_access_configured(info)):
        return "Private"
    return "Connected"


def require_private_release_metadata(info):
    if info.get("RITCBuildEnvironment") != "Release":
        raise ValueError("Private App Store metadata requires a Release build")
    if info.get("RITCEmailOTPEnabled") != "NO":
        raise ValueError("Private App Store release requires email sign-in to be disabled")
    # Adult sign-in, child invitations and the membership screen can use an
    # existing account when all three settings are present, even with OTP off.
    if household_access_configured(info):
        raise ValueError("Private App Store release has connected household access enabled")

    website = info.get("PublicWebsiteURL")
    if website and (not valid_page_url(website) or not is_origin_only(website)):
        raise ValueError("Private App Store release needs a public HTTPS origin for PublicWebsiteURL")
    missing = []
    for key, route in (("PrivacyPolicyURL", "/privacy"), ("SupportURL", "/support")):
        # HelpConfiguration uses an explicit page first. Only PublicWebsiteURL
        # supplies missing pages; an email or the household service cannot.
        page = info.get(key) or (website.rstrip("/") + route if website else "")
        if not valid_page_url(page):
            missing.append(key)
    if missing:
        raise ValueError("Private App Store release needs public HTTPS destinations for " + ", ".join(missing))
