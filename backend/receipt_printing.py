"""Customer receipts rendered from the sale recorded by the cashier."""
from dataclasses import dataclass
from datetime import timedelta
import base64
import io

from PIL import Image, ImageDraw, ImageFont, ImageWin

from label_printing import _arabic, _font

E801M_RECEIPT_PRINTER = 'E801M Receipts'
_LINE_HEIGHT = 34
_FRAME_SIDE_INSET = 3
_FRAME_VERTICAL_INSET = 1
_FRAME_WIDTH = 2
_INNER_PADDING = 7
_VERTICAL_INSET = _FRAME_VERTICAL_INSET + _FRAME_WIDTH + _INNER_PADDING
_E801M_FEED_AND_CUT = b'\x1bJ\xc8\x1bJ\x78\x1dV\x01'
_SIDE_MARGIN = _FRAME_SIDE_INSET + _FRAME_WIDTH + _INNER_PADDING
_CELL_PADDING = 5
_TABLE_HEADINGS = ('المنتج', 'الكمية', 'سعر الوحدة', 'الخصم', 'السعر الإجمالي')


@dataclass(frozen=True)
class _TableLine:
    cells: tuple[str, ...]
    fonts: tuple[ImageFont.ImageFont | ImageFont.FreeTypeFont, ...]
    heading: bool
    top_border: bool
    bottom_border: bool


def receipt_rows(sale, settings, offset):
    def number(value):
        return f'{value:,.2f}'.rstrip('0').rstrip('.')

    def money(value):
        return f'{number(value)} د.ع'

    rows = [('Moon POS', 'title')]
    if logo := (settings.get('branding') or {}).get('logo'):
        rows.insert(0, (logo, 'logo'))
    if business_name := settings.get('business_name'):
        rows.append((business_name, 'business'))
    for key in ('business_phone', 'business_address'):
        if settings.get(key):
            rows.append((settings[key], 'center'))
    rows.extend([('', 'rule'), (f'وصل بيع رقم {sale.id}', 'receipt_number')])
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
    rows.extend([('', 'rule'), ('تفاصيل الطلب • المبالغ بالدينار العراقي', 'normal'),
                 (_TABLE_HEADINGS, 'table_heading')])

    for item in sorted(sale.items, key=lambda item: item.id):
        name = item.product_name
        if item.variant_name and not name.endswith(f' ({item.variant_name})'):
            name = f'{name} ({item.variant_name})'
        quantity = item.quantity or 0
        weighed = item.is_weight is True
        unit_price = '—' if item.unit_selling_price is None else number(item.unit_selling_price)
        if weighed and item.weight_unit_grams:
            if item.unit_selling_price is not None:
                basis = 'كغ' if item.weight_unit_grams == 1000 else f'{item.weight_unit_grams:g}غ'
                unit_price += f'/{basis}'
            units = quantity / item.weight_unit_grams
        elif item.is_weight is False:
            units = quantity
        else:
            units = None
        discount = '—' if units is None else number((item.discount or 0) * units)
        rows.append(((name, f'{quantity:g}{" غ" if weighed else ""}', unit_price,
                      discount, number(item.total_price or 0)), 'table_row'))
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
    table_size = 22 if width == 576 else 18
    fonts = {style: _font(size, bold) for style, size, bold in (
        ('title', 31, True), ('business', 28, True), ('center', 23, False),
        ('receipt_number', 25, True), ('strong', 25, True), ('normal', 23, False),
        ('table_heading', 21 if width == 576 else 17, True),
        ('table_row', table_size, False),
    )}
    bounds = _table_columns(width)
    rendered = []
    for text, style in rows:
        if style == 'logo':
            rendered.append((text, None, style))
        elif style == 'rule':
            rendered.append(('', None, style))
        elif style in {'table_heading', 'table_row'}:
            font = fonts[style]
            cells = []
            cell_fonts = []
            for column, (value, (left, right)) in enumerate(zip(text, bounds)):
                available = right - left - 2 * _CELL_PADDING
                cell_font = font
                if style == 'table_row' and column:
                    amount_text = _arabic(value)
                    size = table_size
                    while size > 1 and scratch.textlength(amount_text, font=cell_font) > available:
                        size -= 1
                        cell_font = _font(size)
                    cells.append([amount_text])
                else:
                    cells.append([_arabic(line) for line in _lines(value, font, available, scratch)])
                cell_fonts.append(cell_font)
            height = max(1, *(len(cell) for cell in cells))
            for index in range(height):
                rendered.append(_TableLine(
                    tuple(cell[index] if index < len(cell) else '' for cell in cells),
                    tuple(cell_fonts), style == 'table_heading', index == 0, index == height - 1,
                ))
        else:
            font = fonts[style]
            rendered.extend((_arabic(line), font, style)
                            for line in _lines(text, font, width - 2 * _SIDE_MARGIN, scratch))
    return rendered


def _table_columns(width):
    left_to_right = [_SIDE_MARGIN]
    printable = width - 2 * _SIDE_MARGIN
    # Width percentages from the left edge, where the line total sits in RTL.
    for edge in (21, 35, 55, 70, 100):
        left_to_right.append(_SIDE_MARGIN + round(printable * edge / 100))
    return tuple(reversed(list(zip(left_to_right, left_to_right[1:]))))


def _receipt_image(lines, width):
    height = len(lines) * _LINE_HEIGHT + 2 * _VERTICAL_INSET
    image = Image.new('RGB', (width, height), 'white')
    canvas = ImageDraw.Draw(image)
    canvas.rectangle(
        (_FRAME_SIDE_INSET, _FRAME_VERTICAL_INSET,
         width - 1 - _FRAME_SIDE_INSET, height - 1 - _FRAME_VERTICAL_INSET),
        outline='black', width=_FRAME_WIDTH,
    )
    columns = _table_columns(width)
    for index, line in enumerate(lines):
        y = _VERTICAL_INSET + index * _LINE_HEIGHT
        if isinstance(line, _TableLine):
            edge = width - _SIDE_MARGIN
            if line.top_border or index == 0:
                canvas.line((_SIDE_MARGIN, y, edge, y), fill='black')
            bottom = y + _LINE_HEIGHT
            if line.bottom_border or index == len(lines) - 1:
                canvas.line((_SIDE_MARGIN, bottom, edge, bottom), fill='black')
            canvas.line((edge, y, edge, bottom), fill='black')
            for column, (value, (left, right)) in enumerate(zip(line.cells, columns)):
                canvas.line((left, y, left, bottom), fill='black')
                font = line.fonts[column]
                if column == 0 and not line.heading:
                    canvas.text((right - _CELL_PADDING, y + 6), value,
                                font=font, fill='black', anchor='rt')
                else:
                    canvas.text(((left + right) // 2, y + 6), value,
                                font=font, fill='black', anchor='mt')
            continue
        text, font, style = line
        if style == 'logo':
            try:
                with Image.open(io.BytesIO(base64.b64decode(text))) as source:
                    logo = source.convert('RGBA')
                    logo.thumbnail((width // 3, _LINE_HEIGHT - 4))
                    left = (width - logo.width) // 2
                    image.paste(logo, (left, y + 2), logo)
            except (ValueError, OSError):
                pass
        elif style == 'rule':
            canvas.line((_SIDE_MARGIN, y + 12, width - _SIDE_MARGIN, y + 12), fill='black', width=2)
        elif style in {'title', 'business', 'center', 'receipt_number'}:
            canvas.text((width // 2, y), text, font=font, fill='black', anchor='mt')
        else:
            canvas.text((width - _SIDE_MARGIN, y + 4), text, font=font, fill='black', anchor='rt')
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
        lines_per_page = (int(page_height / scale) - 2 * _VERTICAL_INSET) // _LINE_HEIGHT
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
