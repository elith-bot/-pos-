import base64
import io
import unittest
from PIL import Image
from system_settings import DEFAULTS, validate_settings
from receipt_printing import _receipt_image


class BrandingTests(unittest.TestCase):
    def test_legacy_settings_get_defaults(self):
        settings = dict(DEFAULTS)
        settings.pop('branding')
        self.assertEqual(validate_settings(settings)['branding'], DEFAULTS['branding'])

    def test_colors_and_images(self):
        image = io.BytesIO()
        Image.new('RGB', (24, 24), 'black').save(image, format='PNG')
        logo = base64.b64encode(image.getvalue()).decode()
        settings = dict(DEFAULTS, branding={'primary': '#abcdef', 'logo': logo})
        branding = validate_settings(settings)['branding']
        self.assertEqual(branding['primary'], '#ABCDEF')
        self.assertEqual(branding['logo'], logo)
        rendered = _receipt_image([(logo, None, 'logo')], 576)
        self.assertEqual(rendered.getpixel((288, 20)), (0, 0, 0))

    def test_invalid_values(self):
        for branding in ({'primary': 'red'}, {'logo': 'not-base64'}, {'unknown': 1}):
            with self.subTest(branding=branding), self.assertRaises(ValueError):
                validate_settings(dict(DEFAULTS, branding=branding))
