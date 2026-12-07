"""Rank catalog matches over product fields and one compatible measurement."""
import re
import unicodedata
from operator import ge, gt, le, lt


ARABIC = str.maketrans('أإآٱىةک ی٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', 'اااايهك ي01234567890123456789')
WORDS = re.compile(r'\d+(?:\.\d+)?|[^\W\d_]+', re.UNICODE)
FILLER = {'اريد', 'ابحث', 'عن', 'منتج', 'بسعر', 'سعره', 'سعر', 'دينار', 'د.ع'}
PRICE_BOUND = re.compile(r'(اقل من|اكثر من|اعلي من|ارخص من|اغلي من|<=|>=|<|>)\s*(\d+(?:\.\d+)?)')
PRICE_TESTS = {'اقل من': lt, 'ارخص من': lt, '<': lt, '<=': le,
               'اكثر من': gt, 'اعلي من': gt, 'اغلي من': gt, '>': gt, '>=': ge}


def normalized(value):
    return ''.join(ch for ch in unicodedata.normalize('NFKC', str(value or '')).lower().translate(ARABIC)
                   if ch != 'ـ' and not unicodedata.combining(ch))


def words(value):
    return WORDS.findall(normalized(value))


def without_article(word):
    return word[2:] if word.startswith('ال') and len(word) >= 5 else word


def near(a, b):
    # Check one insertion, deletion, substitution or adjacent transposition.
    if len(a) > len(b):
        a, b = b, a
    if len(b) - len(a) > 1:
        return False
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y:
            if len(a) != len(b):
                return a[i:] == b[i + 1:]
            return a[i + 1:] == b[i + 1:] or (
                a[i:i + 2] == b[i:i + 2][::-1] and a[i + 2:] == b[i + 2:])
    return True


def match(token, candidates):
    if token in candidates:
        return 5
    if not token.isalpha():
        return 0
    token = without_article(token)
    best = 0
    for candidate in candidates:
        word = without_article(candidate)
        if word == token:
            return 5
        if len(token) >= 2 and word.startswith(token):
            best = max(best, 3)
        elif len(token) >= 4 and word.isalpha() and near(token, word):
            best = max(best, 1)
    return best


def catalog_search(products, query, *, view_costs):
    query = normalized(query[:256]).replace('د.ع', ' ').replace('٫', '.').replace('٬', '')
    query = re.sub(r'(?<=\d),(?=\d{3}\b)', '', query)
    bounds = [(PRICE_TESTS[operator], float(limit)) for operator, limit in PRICE_BOUND.findall(query)]
    text = PRICE_BOUND.sub(' ', query).replace('سعر البيع', ' ')
    exact_query = query.strip()
    tokens = list(dict.fromkeys(token for token in words(text) if token not in FILLER))[:12]
    if not tokens and not bounds:
        return products
    results = []
    for product in products:
        title = set(words(product['name']))
        common = title | set(words(product.get('category'))) | set(words(product.get('description')))
        barcode = normalized(product.get('barcode'))
        prices_shared = product.get('shared_prices', True)
        variants = product.get('variants') or [None]
        best = 0
        for variant in variants:
            fields = set(common)
            code = normalized((variant or {}).get('barcode'))
            source = product if variant is None or prices_shared else variant
            price = source.get('selling_price', 0)
            if any(not test(price, limit) for test, limit in bounds):
                continue
            if exact_query and exact_query in (barcode, code):
                best = max(best, 1000)
            fields.update(words(barcode))
            for key in ('selling_price', 'purchase_price') if view_costs else ('selling_price',):
                if isinstance(source.get(key), (int, float)):
                    fields.add(format(source[key], '.12g'))
            if variant is not None:
                fields.update(words(variant.get('name')))
                fields.update(words(variant.get('description')))
                fields.update(words(code))
                for key, value in (variant.get('attributes') or {}).items():
                    fields.update(words(key))
                    fields.update(words(value))
            stock = product['stock_quantity'] if variant is None or product.get('shared_stock') else variant['stock_quantity']
            fields.update(('متوفر', 'متاح') if stock > 0 else ('نافد', 'نفد'))
            scores = [match(token, fields) for token in tokens]
            if all(scores):
                best = max(best, 1 + sum(scores) + sum(match(token, title) > 0 for token in tokens))
        if best:
            results.append((best, product))
    return [product for _, product in sorted(results, key=lambda p: -p[0])]
