"""Small HTTPS client for the optional activation relay."""
import json
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


def relay_url(value):
    parsed = urlsplit(value.strip().rstrip('/'))
    if (parsed.scheme != 'https' or not parsed.hostname or parsed.username or
            parsed.password or parsed.query or parsed.fragment):
        raise ValueError('عنوان خدمة التفعيل يجب أن يبدأ بـ HTTPS.')
    return parsed.geturl()


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def relay_call(url, path, body, bearer):
    request = Request(relay_url(url) + path, data=json.dumps(body).encode(), headers={
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ' + bearer,
    })
    with build_opener(NoRedirect()).open(request, timeout=4) as response:
        message = response.read(70001)
    if len(message) > 70000:
        raise ValueError('رد خدمة التفعيل أكبر من الحد المسموح.')
    return json.loads(message)
