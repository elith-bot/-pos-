"""Customer receipts rendered from the sale recorded by the cashier."""
from datetime import timedelta

from PIL import Image, ImageDraw, ImageWin

from label_printing import _arabic, _font

E801M_RECEIPT_PRINTER = 'E801M Receipts'
_LINE_HEIGHT = 34
_MARGIN = 24
_E801M_FEED_AND_CUT = b'\x1bJ\xc8' * 2 + b'\x1dV\x01'


def receipt_rows(sale, settings, offset):
    def money(value):
        return f'{value:,.2f}'.rstrip('0').rstrip('.') + ' د.ع'

    rows = [('Moon POS', 'title')]
    if business_name := settings.get('business_name'):
        rows.append((business_name, 'business'))
    for key in ('business_phone', 'business_address'):
        if settings.get(key):
            rows.append((settings[key], 'center'))
    rows.extend([('', 'rule'), (f'وصل بيع #{sale.id}', 'strong')])
    if sale.created_at:
        date = (sale.created_at + timedelta(minutes=offset)).strftime('%Y-%m-%d %H:%M')
        rows.append((f'التاريخ والوقت: {date}', 'normal'))
    rows.append((f'الكاشير: {sale.cashier_name or "—"}', 'normal'))
    kind = {'direct': 'بيع مباشر', 'table': 'طلب طاولة', 'game': 'جلسة لعب'}.get(sale.order_type)
    if kind:
        rows.append((f'نوع الطلب: {kind}', 'normal'))
    if sale.table_name:
        label = 'المحطة' if sale.order_type == 'game' else 'الطاولة'
        rows.append((f'{label}: {sale.table_name}', 'normal'))
    rows.append((f'طريقة الدفع: {sale.payment_method or "—"}', 'normal'))
    rows.extend([('', 'rule'), ('تفاصيل الطلب', 'strong')])

    for line_number, item in enumerate(sorted(sale.items, key=lambda item: item.id), 1):
        name = item.product_name
        if item.variant_name and not name.endswith(f' ({item.variant_name})'):
            name = f'{name} ({item.variant_name})'
        quantity = item.quantity or 0
        weighed = item.is_weight is True
        rows.append((f'{line_number}. {name}', 'strong'))
        rows.append((f'الكمية: {quantity:g}{" غ" if weighed else ""}', 'normal'))
        if weighed and item.weight_unit_grams:
            basis = f'لكل {item.weight_unit_grams:g} غ'
            units = quantity / item.weight_unit_grams
        elif item.is_weight is False:
            basis = 'للوحدة'
            units = quantity
        else:
            basis = None
            units = None
        if basis is not None and item.unit_selling_price is not None:
            rows.append((f'السعر {basis}: {money(item.unit_selling_price)}', 'normal'))
            discount = (item.discount or 0) * units
            if round(discount, 2):
                rows.append((f'خصم الصنف: {money(discount)}', 'normal'))
        rows.extend([
            (f'صافي الصنف: {money(item.total_price or 0)}', 'normal'),
            ('', 'rule'),
        ])
    rows.extend([
        (f'المجموع قبل الخصم: {money(sale.total_selling_amount or 0)}', 'normal'),
        (f'مجموع الخصم: {money(sale.total_discount or 0)}', 'normal'),
        (f'الإجمالي: {money((sale.total_selling_amount or 0) - (sale.total_discount or 0))}', 'strong'),
    ])
    return rows


def _lines(text, font, width, draw):
    line = ''
    for word in text.split():
        proposed = f'{line} {word}'.strip()
        if line and draw.textlength(_arabic(proposed), font=font) > width:
            yield line
            line = word
        else:
            line = proposed
        while draw.textlength(_arabic(line), font=font) > width:
            cut = len(line) - 1
            while cut > 1 and draw.textlength(_arabic(line[:cut]), font=font) > width:
                cut -= 1
            yield line[:cut]
            line = line[cut:]
    if line:
        yield line


def _render_lines(rows, width):
    scratch = ImageDraw.Draw(Image.new('RGB', (1, 1)))
    fonts = {style: _font(size, bold) for style, size, bold in (
        ('title', 31, True), ('business', 28, True), ('center', 23, False),
        ('strong', 25, True), ('normal', 23, False),
    )}
    rendered = []
    for text, style in rows:
        if style == 'rule':
            rendered.append(('', None, style))
        else:
            font = fonts[style]
            rendered.extend((_arabic(line), font, style)
                            for line in _lines(text, font, width - 28, scratch))
    return rendered


def _receipt_image(lines, width):
    image = Image.new('RGB', (width, len(lines) * _LINE_HEIGHT + _MARGIN), 'white')
    canvas = ImageDraw.Draw(image)
    for index, (text, font, style) in enumerate(lines):
        y = 12 + index * _LINE_HEIGHT
        if style == 'rule':
            canvas.line((14, y + 12, width - 14, y + 12), fill='black', width=2)
        elif style in {'title', 'business', 'center'}:
            canvas.text((width // 2, y), text, font=font, fill='black', anchor='mt')
        else:
            canvas.text((width - 14, y), text, font=font, fill='black', anchor='rt')
    return image


def _escpos_receipt(lines, width):
    image = _receipt_image(lines, width).convert('1', dither=Image.Dither.NONE)
    payload = bytearray(b'\x1b@')
    for top in range(0, image.height, 256):
        stripe = image.crop((0, top, width, min(top + 256, image.height)))
        payload.extend(b'\x1dv0\x00')
        payload.extend((width // 8).to_bytes(2, 'little'))
        payload.extend(stripe.height.to_bytes(2, 'little'))
        payload.extend(byte ^ 255 for byte in stripe.tobytes())
    payload.extend(_E801M_FEED_AND_CUT)
    return bytes(payload)


def _print_raw(printer, payload, sale_id):
    import win32print

    handle = win32print.OpenPrinter(printer)
    try:
        win32print.StartDocPrinter(handle, 1, (f'POS Receipt #{sale_id}', None, 'RAW'))
        try:
            win32print.StartPagePrinter(handle)
            if win32print.WritePrinter(handle, payload) != len(payload):
                raise OSError('طابعة الوصولات لم تستلم الوصل كاملاً.')
            win32print.EndPagePrinter(handle)
            win32print.EndDocPrinter(handle)
        except Exception:
            win32print.AbortPrinter(handle)
            raise
    finally:
        win32print.ClosePrinter(handle)


def print_receipt(printer, paper, rows, sale_id):
    # Printable widths for common 203 DPI thermal rolls, including side margins.
    width = 384 if paper == 58 else 576
    rendered = _render_lines(rows, width)
    if printer == E801M_RECEIPT_PRINTER:
        _print_raw(printer, _escpos_receipt(rendered, width), sale_id)
        return

    import win32ui

    dc = win32ui.CreateDC()
    try:
        dc.CreatePrinterDC(printer)
        page_width, page_height = dc.GetDeviceCaps(8), dc.GetDeviceCaps(10)
        draw_width = min(page_width, round(width * dc.GetDeviceCaps(88) / 203))
        if draw_width <= 0:
            raise OSError('طابعة الوصولات غير جاهزة.')
        scale = draw_width / width
        lines_per_page = (int(page_height / scale) - _MARGIN) // _LINE_HEIGHT
        if lines_per_page < 1:
            raise OSError('مقاس الورق في تعريف الطابعة غير صالح.')
        dc.StartDoc(f'POS Receipt #{sale_id}')
        try:
            for start in range(0, len(rendered), lines_per_page):
                lines = rendered[start:start + lines_per_page]
                image = _receipt_image(lines, width)
                left = (page_width - draw_width) // 2
                dc.StartPage()
                ImageWin.Dib(image).draw(dc.GetHandleOutput(),
                                         (left, 0, left + draw_width, round(image.height * scale)))
                dc.EndPage()
            dc.EndDoc()
        except Exception:
            dc.AbortDoc()
            raise
    finally:
        dc.DeleteDC()
