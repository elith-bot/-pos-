"""Customer receipts rendered from the sale recorded by the cashier."""
from datetime import timedelta

from PIL import Image, ImageDraw, ImageWin

from label_printing import _arabic, _font


def receipt_rows(sale, settings, offset):
    def money(value):
        return f'{value:,.2f}'.rstrip('0').rstrip('.') + ' د.ع'

    rows = [(settings.get('business_name') or 'الكاشير', True)]
    for key in ('business_phone', 'business_address'):
        if settings.get(key):
            rows.append((settings[key], False))
    rows.extend([
        (f'وصل بيع #{sale.id}', True),
        ((sale.created_at + timedelta(minutes=offset)).strftime('%Y-%m-%d %H:%M')
         if sale.created_at else '', False),
        (f'الكاشير: {sale.cashier_name or "—"}', False),
        (f'الدفع: {sale.payment_method or "—"}', False),
    ])
    if sale.table_name:
        label = 'المحطة' if sale.order_type == 'game' else 'الطاولة'
        rows.append((f'{label}: {sale.table_name}', False))
    for item in sale.items:
        name = ' - '.join(filter(None, (item.product_name, item.variant_name)))
        unit = ' غ' if item.is_weight is True else ''
        rows.extend([
            (name, True),
            (f'{item.quantity:g}{unit} | {money(item.total_price)}', False),
        ])
    rows.extend([
        (f'المجموع: {money(sale.total_selling_amount or 0)}', False),
        (f'الخصم: {money(sale.total_discount or 0)}', False),
        (f'الإجمالي: {money((sale.total_selling_amount or 0) - (sale.total_discount or 0))}', True),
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


def print_receipt(printer, paper, rows, sale_id):
    import win32ui

    # Printable widths for common 203 DPI thermal rolls, including side margins.
    width = 384 if paper == 58 else 576
    line_height = 32
    scratch = ImageDraw.Draw(Image.new('RGB', (1, 1)))
    rendered = []
    for text, bold in rows:
        font = _font(25 if bold else 23, bold)
        rendered.extend((_arabic(line), font) for line in _lines(text, font, width - 28, scratch))

    dc = win32ui.CreateDC()
    try:
        dc.CreatePrinterDC(printer)
        page_width, page_height = dc.GetDeviceCaps(8), dc.GetDeviceCaps(10)
        draw_width = min(page_width, round(width * dc.GetDeviceCaps(88) / 203))
        if draw_width <= 0:
            raise OSError('طابعة الوصولات غير جاهزة.')
        scale = draw_width / width
        lines_per_page = (int(page_height / scale) - 24) // line_height
        if lines_per_page < 1:
            raise OSError('مقاس الورق في تعريف الطابعة غير صالح.')
        dc.StartDoc(f'POS Receipt #{sale_id}')
        try:
            for start in range(0, len(rendered), lines_per_page):
                lines = rendered[start:start + lines_per_page]
                height = len(lines) * line_height + 24
                image = Image.new('RGB', (width, height), 'white')
                canvas = ImageDraw.Draw(image)
                for index, (text, font) in enumerate(lines):
                    canvas.text((width - 14, 12 + index * line_height), text,
                                font=font, fill='black', anchor='rt')
                left = (page_width - draw_width) // 2
                dc.StartPage()
                ImageWin.Dib(image).draw(dc.GetHandleOutput(),
                                         (left, 0, left + draw_width, round(height * scale)))
                dc.EndPage()
            dc.EndDoc()
        except Exception:
            dc.AbortDoc()
            raise
    finally:
        dc.DeleteDC()
