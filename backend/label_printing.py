"""Windows sticker-label printing for POS products.

The service deliberately keeps printer discovery and raw Windows printing on the
local cashier machine.  Nothing is sent to a cloud service or another device.
"""
from __future__ import annotations

import base64
import io
import random
import re
from datetime import datetime

from PIL import Image, ImageDraw, ImageFont


BARCODE_PREFIX = '201386'


def available_printers():
    try:
        import win32print
        flags = win32print.PRINTER_ENUM_LOCAL | win32print.PRINTER_ENUM_CONNECTIONS
        names = [row[2] for row in win32print.EnumPrinters(flags)]
    except Exception:
        return [], None
    try:
        default = win32print.GetDefaultPrinter()
    except Exception:
        default = None
    return names, default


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


def _tspl_label(image, copies):
    # 50 x 25 mm at 8 dots/mm. Pillow packs black as 0, white as 1,
    # matching the bitmap polarity used by the working PT-260 workflow.
    bitmap = image.resize((400, 200), Image.Resampling.LANCZOS).convert(
        'L'
    ).point(lambda pixel: 255 if pixel >= 160 else 0, mode='1')
    header = b'SIZE 50 mm, 25 mm\r\nGAP 2 mm, 0 mm\r\nDIRECTION 0\r\nCLS\r\nBITMAP 0,0,50,200,0,'
    return header + bitmap.tobytes() + f'\r\nPRINT {copies},1\r\n'.encode('ascii')


def _send_tspl(win32print, printer_name, data):
    printer = win32print.OpenPrinter(printer_name)
    try:
        win32print.StartDocPrinter(printer, 1, ('POS Sticker Label', None, 'RAW'))
        try:
            win32print.StartPagePrinter(printer)
            if win32print.WritePrinter(printer, data) != len(data):
                raise OSError('طابور الطباعة لم يستلم الستيكر كاملاً.')
            win32print.EndPagePrinter(printer)
            win32print.EndDocPrinter(printer)
        except Exception:
            win32print.AbortPrinter(printer)
            raise
    finally:
        win32print.ClosePrinter(printer)


def print_stickers(printer_name, store_name, product_name, price, barcode, copies):
    """Send a rendered Arabic label to a Windows sticker printer."""
    if not printer_name:
        return False, 'اختر طابعة الستيكرات أولاً.'
    try:
        import win32print
    except Exception:
        return False, 'مكوّن طباعة ويندوز غير متوفر في هذه النسخة. أعد بناء البرنامج بعد تثبيت pywin32.'

    try:
        image = sticker_image(store_name, product_name, price, barcode)
        # Send via the Windows queue; Windows owns the USB or other port.
        if re.search(r'\bPT[\s\-‐‑‒–—]*260\b', printer_name, re.IGNORECASE):
            _send_tspl(win32print, printer_name, _tspl_label(image, copies))
            return True, f'تم إرسال {copies} ستيكر إلى الطابعة.'

        import win32ui
        from PIL import ImageWin

        printer = win32print.OpenPrinter(printer_name)
        hdc = win32ui.CreateDC()
        hdc.CreatePrinterDC(printer_name)
        dib = ImageWin.Dib(image)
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
