"""Windows sticker-label printing for POS products.

The service deliberately keeps printer discovery and raw Windows printing on the
local cashier machine.  Nothing is sent to a cloud service or another device.
"""
from __future__ import annotations

import base64
import io
import random
from datetime import datetime

from PIL import Image, ImageDraw, ImageFont


BARCODE_PREFIX = '201386'


def available_printers():
    try:
        import win32print
        flags = win32print.PRINTER_ENUM_LOCAL | win32print.PRINTER_ENUM_CONNECTIONS
        names = [row[2] for row in win32print.EnumPrinters(flags)]
        default = win32print.GetDefaultPrinter()
        return names, default
    except Exception:
        return [], None


def make_barcode(product_exists):
    """Generate a numeric, locally unique Code-128-compatible barcode."""
    while True:
        stamp = datetime.now().strftime('%m%d%H%M%S')
        value = f'{BARCODE_PREFIX}{stamp}{random.randint(10, 99)}'
        if not product_exists(value):
            return value


def _arabic(value):
    try:
        import arabic_reshaper
        from bidi.algorithm import get_display
        return get_display(arabic_reshaper.reshape(str(value or '')))
    except Exception:
        return str(value or '')


def _font(size, bold=False):
    candidates = [
        'C:/Windows/Fonts/arialbd.ttf' if bold else 'C:/Windows/Fonts/arial.ttf',
        'C:/Windows/Fonts/tahoma.ttf',
    ]
    for path in candidates:
        try:
            return ImageFont.truetype(path, size)
        except Exception:
            continue
    return ImageFont.load_default()


def sticker_image(store_name, product_name, price, barcode):
    """Create the same 50×25 mm visual layout used by the reference system."""
    image = Image.new('RGB', (600, 300), 'white')
    draw = ImageDraw.Draw(image)
    draw.text((300, 22), _arabic(store_name), fill='black', font=_font(22, True), anchor='mm')
    draw.text((300, 58), _arabic(str(product_name)[:30]), fill='black', font=_font(30, True), anchor='mm')

    try:
        import barcode as barcode_library
        from barcode.writer import ImageWriter
        code = barcode_library.get_barcode_class('code128')(str(barcode), writer=ImageWriter())
        barcode_image = code.render(writer_options={
            'write_text': False, 'module_height': 12.0, 'quiet_zone': 2.0,
        }).convert('RGB').resize((500, 105))
        image.paste(barcode_image, (50, 85))
    except Exception:
        # A visible fallback lets the user know the optional barcode renderer
        # is absent, instead of silently producing a blank label.
        draw.rectangle((50, 85, 550, 190), outline='black', width=2)
        draw.text((300, 137), str(barcode), fill='black', font=_font(24, True), anchor='mm')

    draw.text((300, 212), str(barcode), fill='black', font=_font(20, True), anchor='mm')
    draw.text((565, 270), f'{float(price):,.0f} د.ع', fill='black', font=_font(28, True), anchor='rs')
    return image


def preview_data_url(store_name, product_name, price, barcode):
    out = io.BytesIO()
    sticker_image(store_name, product_name, price, barcode).save(out, format='PNG')
    return 'data:image/png;base64,' + base64.b64encode(out.getvalue()).decode('ascii')


def print_stickers(printer_name, store_name, product_name, price, barcode, copies):
    """Send a rendered Arabic label to a Windows sticker printer."""
    if not printer_name:
        return False, 'اختر طابعة الستيكرات أولاً.'
    try:
        import win32print
        import win32ui
        from PIL import ImageWin
    except Exception:
        return False, 'مكوّن طباعة ويندوز غير متوفر في هذه النسخة. أعد بناء البرنامج بعد تثبيت pywin32.'

    try:
        printer = win32print.OpenPrinter(printer_name)
        hdc = win32ui.CreateDC()
        hdc.CreatePrinterDC(printer_name)
        dib = ImageWin.Dib(sticker_image(store_name, product_name, price, barcode))
        try:
            for _ in range(max(1, int(copies))):
                hdc.StartDoc('POS Sticker Label')
                hdc.StartPage()
                width = hdc.GetDeviceCaps(8)  # HORZRES
                height = hdc.GetDeviceCaps(10)  # VERTRES
                dib.draw(hdc.GetHandleOutput(), (0, 0, width, height))
                hdc.EndPage()
                hdc.EndDoc()
        finally:
            hdc.DeleteDC()
            win32print.ClosePrinter(printer)
        return True, f'تم إرسال {copies} ستيكر إلى الطابعة.'
    except Exception as error:
        return False, f'تعذر إرسال الطباعة: {error}'
