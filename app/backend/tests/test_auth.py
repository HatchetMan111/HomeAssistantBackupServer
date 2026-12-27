from __future__ import annotations

from habackup.auth import encode_basic_auth, hash_password, parse_basic_auth, verify_password


def test_hash_and_verify_roundtrip():
    encoded = hash_password("geheim", iterations=1000, salt=b"0123456789abcdef")
    assert encoded.startswith("pbkdf2_sha256$1000$")
    assert verify_password("geheim", encoded) is True
    assert verify_password("falsch", encoded) is False


def test_hash_is_salted():
    first = hash_password("geheim", iterations=1000)
    second = hash_password("geheim", iterations=1000)
    assert first != second
    assert verify_password("geheim", first)
    assert verify_password("geheim", second)


def test_verify_rejects_malformed_hashes():
    for encoded in ("", "plain", "md5$1$aa$bb", "pbkdf2_sha256$0$aa$bb", "pbkdf2_sha256$x$aa$bb",
                    "pbkdf2_sha256$1000$zz$bb", "pbkdf2_sha256$1000$aa$zz", "pbkdf2_sha256$1000$$bb"):
        assert verify_password("geheim", encoded) is False


def test_parse_basic_auth():
    header = encode_basic_auth("admin", "p:a:ss")
    assert parse_basic_auth(header) == ("admin", "p:a:ss")
    assert parse_basic_auth("Bearer abc") is None
    assert parse_basic_auth(None) is None
    assert parse_basic_auth("Basic !!!") is None
    assert parse_basic_auth("Basic " + __import__("base64").b64encode(b"nocolon").decode()) is None


def test_non_utf8_header_is_rejected():
    import base64

    payload = base64.b64encode(b"\xff\xfe").decode()
    assert parse_basic_auth(f"Basic {payload}") is None


def test_encode_basic_auth_format():
    value = encode_basic_auth("admin", "pw")
    assert value.startswith("Basic ")
    assert parse_basic_auth(value) == ("admin", "pw")
