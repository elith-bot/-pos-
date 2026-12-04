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
from zlib import crc32

from PIL import Image, ImageDraw, ImageFont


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


def make_barcode(category, barcode_exists, family_exists, *, variant=False, related=()):
    """Generate date/time + category + product family + item number (20 digits)."""
    stamp = datetime.now().strftime('%y%m%d%H%M')
    category_code = crc32(category.strip().casefold().encode('utf-8')) % 10000
    family = None
    for code in related:
        if not re.fullmatch(r'[0-9]{20}', code):
            continue
        try:
            datetime.strptime(code[:10], '%y%m%d%H%M')
        except ValueError:
            continue
        family = code[:17]
        break
    if family is None:
        seed = random.randrange(1000)
        for offset in range(1000):
            candidate = f'{stamp}{category_code:04d}{(seed + offset) % 1000:03d}'
            if not family_exists(candidate):
                family = candidate
                break
        if family is None:
            raise ValueError('تعذر تخصيص باركود جديد لهذه الفئة حالياً. حاول بعد دقيقة.')

    numbers = range(1, 1000) if variant else (0,)
    for number in numbers:
        code = f'{family}{number:03d}'
        if code not in related and not barcode_exists(code):
            return code
    raise ValueError('لا يوجد رقم باركود متاح ضمن مجموعة هذا المنتج.')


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


def _centered_text(draw, text, top, bottom, size):
    """Fit and center the actual ink within a label row and its side margins."""
    text = _arabic(' '.join(str(text or '').split()))
    for font_size in range(size, 11, -1):
        font = _font(font_size, True)
        left, upper, right, lower = draw.textbbox((0, 0), text, font=font)
        if right - left <= 500 and lower - upper <= bottom - top:
            break
    else:
        while text and right - left > 500:
            text = text[:-2] + '…' if len(text) > 1 else ''
            left, upper, right, lower = draw.textbbox((0, 0), text, font=font)
        if lower - upper > bottom - top:
            return
    draw.text(
        (300 - (left + right) / 2, (top + bottom - upper - lower) / 2),
        text, fill='black', font=font,
    )


def sticker_image(store_name, product_name, price, barcode):
    """Render a centered 50×25 mm label with room for feed alignment."""
    image = Image.new('RGB', (600, 300), 'white')
    draw = ImageDraw.Draw(image)
    _centered_text(draw, store_name, 34, 68, 31)
    _centered_text(draw, product_name, 72, 112, 42)

    try:
        import barcode as barcode_library
        from barcode.writer import ImageWriter
        code = barcode_library.get_barcode_class('code128')(str(barcode), writer=ImageWriter())
        barcode_image = code.render(writer_options={
            'write_text': False, 'module_height': 12.0, 'quiet_zone': 2.0,
        }).convert('RGB').resize((532, 90))
        image.paste(barcode_image, (34, 113))
    except Exception:
        # A visible fallback lets the user know the optional barcode renderer
        # is absent, instead of silently producing a blank label.
        draw.rectangle((34, 113, 565, 202), outline='black', width=2)
        _centered_text(draw, barcode, 121, 195, 30)

    _centered_text(draw, barcode, 207, 239, 38)
    _centered_text(draw, f'{float(price):,.0f} د.ع', 242, 280, 39)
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
