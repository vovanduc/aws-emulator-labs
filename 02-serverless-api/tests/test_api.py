"""Calls the deployed API over HTTPS. Run after ./deploy.sh, in a shell where emulator/env.sh was sourced."""
import os
import pathlib

import pytest
import requests

URL_FILE = pathlib.Path(__file__).parent.parent / ".api-url"
ORDER = {"customer": "an", "items": [{"sku": "A1", "qty": 2, "price": 9.5}, {"sku": "B2", "qty": 1, "price": 5}]}


@pytest.fixture(scope="session")
def api():
    base = URL_FILE.read_text().strip()  # written by deploy.sh
    session = requests.Session()
    session.verify = os.environ["AWS_CA_BUNDLE"]  # the emulator's self-signed CA
    session.base_url = base
    return session


def call(api, method, path, **kwargs):
    return api.request(method, api.base_url + path, timeout=30, **kwargs)


def test_create_order(api):
    r = call(api, "POST", "/orders", json=ORDER)
    assert r.status_code == 201
    order = r.json()
    assert order["status"] == "PENDING"
    assert order["customer"] == "an"
    assert order["total"] == 24
    assert order["items"] == ORDER["items"]
    assert order["orderId"] and order["createdAt"].endswith("Z")


def test_get_order(api):
    created = call(api, "POST", "/orders", json=ORDER).json()
    r = call(api, "GET", f"/orders/{created['orderId']}")
    assert r.status_code == 200
    assert r.json() == created


def test_list_orders(api):
    created = call(api, "POST", "/orders", json=ORDER).json()
    r = call(api, "GET", "/orders")
    assert r.status_code == 200
    assert created["orderId"] in [o["orderId"] for o in r.json()]


def test_unknown_order_is_404(api):
    r = call(api, "GET", "/orders/does-not-exist")
    assert r.status_code == 404
    assert "message" in r.json()


@pytest.mark.parametrize(
    "body",
    [
        {"customer": "an"},  # no items
        {"customer": "an", "items": []},
        {"items": ORDER["items"]},  # no customer
        {"customer": "an", "items": [{"sku": "A1", "qty": 0, "price": 1}]},
        {"customer": "an", "items": [{"sku": "A1", "qty": "2", "price": 1}]},
    ],
)
def test_bad_body_is_400(api, body):
    r = call(api, "POST", "/orders", json=body)
    assert r.status_code == 400
    assert r.json()["message"]


def test_non_json_body_is_400(api):
    r = call(api, "POST", "/orders", data="not json")
    assert r.status_code == 400
    assert r.json()["message"]
