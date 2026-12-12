"""Run the cloud console and device activation mailbox behind HTTPS."""
import os
from pathlib import Path

from waitress import serve
from werkzeug.test import Client

from flutter_bridge import ROOT, create_bridge
from activation_relay import create_relay
from activation_transport import relay_url


def create_cloud_app(root, data, web_root, admin_token, relay_token, activation_url, *,
                     key_provider=None):
    if len(admin_token) < 32 or len(relay_token) < 32 or admin_token == relay_token:
        raise ValueError('Use two distinct random secrets of at least 32 characters.')
    activation_url = relay_url(activation_url)
    if not (web_root / 'index.html').is_file():
        raise ValueError('Build the Flutter web admin first.')
    if not data.is_absolute() or data.resolve().is_relative_to(root.resolve()):
        raise ValueError('Set a persistent data folder outside the source checkout.')
    data.mkdir(parents=True, exist_ok=True)
    relay = create_relay(data / 'activation-requests.sqlite3', relay_token)

    def relay_request(url, path, body, bearer):
        if relay_url(url) != activation_url:
            raise ValueError('عنوان التفعيل لهذه النسخة يختلف عن عنوان الخادم.')
        with Client(relay).post(path, json=body, headers={
            'Authorization': f'Bearer {bearer}',
        }) as response:
            if response.status_code != 200:
                raise ValueError('تعذرت مزامنة طلب التفعيل.')
            return response.get_json()

    admin = create_bridge(root, data, admin_token, web_root, key_provider,
                          download_exports=True, request_relay=relay_request,
                          relay_settings=(activation_url, relay_token))

    def application(environ, start_response):
        if environ.get('PATH_INFO') == '/v1/device':
            return relay(environ, start_response)
        return admin(environ, start_response)

    return application


def main():
    data = Path(os.environ['POS_CLOUD_DATA_DIR'])
    web = ROOT / 'release-build' / 'flutter-admin' / 'admin-web'
    app = create_cloud_app(ROOT, data, web, os.environ['POS_ADMIN_WEB_TOKEN'],
                           os.environ['POS_RELAY_TOKEN'], os.environ['POS_RELAY_URL'])
    serve(app, host='127.0.0.1', port=8091, threads=8)


if __name__ == '__main__':
    main()
