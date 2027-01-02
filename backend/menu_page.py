MENU_HTML = r"""<!doctype html>
<html lang="ar" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="theme-color" content="#152e35">
<title>Moon POS | المنيو الإلكتروني</title>
<style>
*{box-sizing:border-box}
:root{--ink:#182f35;--muted:#61747a;--paper:#f7f5ef;--surface:#fffefa;--line:#e3e4db;--teal:#176e65;--gold:#d6ab67;--shadow:0 12px 35px #243e3510}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.55 Tahoma,Arial,sans-serif}
button,input,select{font:inherit}button,a{touch-action:manipulation}button{cursor:pointer}
button:focus-visible,a:focus-visible,input:focus-visible,select:focus-visible{outline:3px solid #c58a32;outline-offset:3px}
button:disabled{opacity:.55;cursor:default}a{color:inherit}h1,h2,h3,p{margin:0}
.shell{max-width:1400px;margin:auto;padding-inline:clamp(16px,4vw,60px)}
.top{background:#152e35;color:#f8f4e8;border-bottom:1px solid #ffffff19}
.top{background:color-mix(in srgb,var(--teal) 35%,#152e35)}
.hero{background:linear-gradient(115deg,color-mix(in srgb,var(--teal) 78%,#182f35),#152e35 80%)!important}
button:focus-visible,a:focus-visible,input:focus-visible,select:focus-visible{outline-color:var(--brand-primary,var(--gold))}
.top-inner{min-height:66px;display:flex;align-items:center;justify-content:space-between;gap:12px}
.brand{display:flex;align-items:center;gap:10px;direction:ltr}
.mark{width:36px;height:36px;border:1px solid #d6ab6799;border-radius:12px;display:grid;place-items:center;color:var(--gold);font-size:24px}
.brand b{font-size:19px;letter-spacing:.04em}.brand small{display:block;color:#c1cfc9;font-size:10px;letter-spacing:.12em}
.location{border:1px solid #ffffff35;border-radius:30px;padding:7px 14px;font-size:13px;color:#dce7df}
.hero{background:radial-gradient(ellipse at 15% 30%,#36615a 0%,transparent 44%),linear-gradient(115deg,#1c4646,#152e35 68%);color:#fffaf0;overflow:hidden}
.hero-inner{min-height:242px;display:flex;align-items:center;position:relative;padding-block:30px}
.hero-copy{position:relative;z-index:1;max-width:75%}
.business-title{display:flex;align-items:center;gap:15px}
.business-mark{width:62px;height:62px;flex:none;display:grid;place-items:center;border-radius:19px;
 background:color-mix(in srgb,var(--brand-background,#f1f5f9) 80%,transparent);color:var(--brand-secondary,#176e65);
 border:1px solid color-mix(in srgb,var(--brand-accent,#d6ab67) 75%,transparent);box-shadow:0 8px 24px #10282c20}
.business-mark svg{width:31px;height:31px}.business-mark img{width:100%;height:100%;object-fit:contain;padding:7px;border-radius:18px;background:white}
.business-title h1{min-width:0;overflow-wrap:anywhere}
.eyebrow{display:inline-flex;align-items:center;gap:8px;color:#e4bf82;font-size:12px;font-weight:bold;letter-spacing:.02em}
.eyebrow:before{content:"";width:24px;height:2px;background:var(--gold)}
h1{font-size:clamp(32px,5vw,65px);line-height:1.25;margin:10px 0 6px;letter-spacing:-.035em}
.hero-copy p{color:#d5e2d9;font-size:clamp(14px,1.6vw,19px)}
.hero-art{position:absolute;left:2%;top:50%;transform:translateY(-50%);width:clamp(145px,28vw,380px);opacity:.9;pointer-events:none}
.workspace{display:grid;grid-template-columns:minmax(0,1fr) 320px;gap:26px;align-items:start;padding-block:26px 48px}
.toolbar{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;margin-bottom:16px}
.toolbar h2{font-size:clamp(22px,2.5vw,32px)}.sub{font-size:13px;color:var(--muted)}
.search{display:flex;align-items:center;gap:9px;background:var(--surface);border:1px solid var(--line);border-radius:14px;padding:0 13px;min-width:180px;flex:0 1 250px}
.search svg{width:19px;height:19px;color:var(--muted);flex:none}.search input{border:0;background:transparent;outline:none;min-width:0;width:100%;padding:11px 0;color:var(--ink)}
.tabs{display:flex;gap:8px;overflow:auto;padding:2px 0 14px;scrollbar-width:thin}
.tabs button{white-space:nowrap;border:1px solid var(--line);background:var(--surface);color:var(--muted);border-radius:25px;padding:8px 17px;font-weight:bold;font-size:14px}
.tabs button.active{background:var(--teal);color:white;border-color:var(--teal)}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(225px,100%),1fr));gap:15px}
.card{background:var(--surface);border:1px solid var(--line);border-radius:20px;overflow:hidden;box-shadow:var(--shadow);display:flex;flex-direction:column;min-width:0}
.visual{height:138px;position:relative;display:grid;place-items:center;overflow:hidden;background:linear-gradient(135deg,color-mix(in srgb,var(--brand-primary,#0EA5E9) 13%,var(--brand-background,#F1F5F9)),color-mix(in srgb,var(--brand-accent,#D6AB67) 28%,var(--brand-background,#F1F5F9)))}
.visual:before,.visual:after{content:"";position:absolute;border:1px solid #ffffff75;border-radius:50%;width:160px;height:160px;left:-65px;top:-90px}
.visual:after{left:auto;top:auto;right:-50px;bottom:-100px;width:200px;height:200px}
.visual svg{width:86px;height:86px;color:var(--brand-secondary,#176E65);position:relative;z-index:1}
.visual img{position:absolute;inset:0;width:100%;height:100%;object-fit:cover;z-index:2}
.visual.warm{background:linear-gradient(135deg,#f1e0c5,#e5c594)}.visual.warm svg{color:#855c31}
.visual.rose{background:linear-gradient(135deg,#efddd5,#d9b7a8)}.visual.rose svg{color:#86544a}
.card-body{padding:15px;display:flex;flex-direction:column;gap:8px;flex:1}
.tag{font-size:11px;font-weight:bold;color:var(--teal);background:#e1eee6;border-radius:20px;padding:3px 9px;align-self:flex-start}
.card h3{font-size:19px;line-height:1.45}.description{color:var(--muted);font-size:13px;line-height:1.6}
.price{font-size:18px;font-weight:bold;color:var(--teal);margin-top:auto}
select,.qty-input{background:white;color:var(--ink);border:1px solid var(--line);border-radius:10px;padding:8px;max-width:100%}
.controls{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
.primary{border:0;border-radius:11px;background:var(--teal);color:white;font-weight:bold;padding:11px 16px}
.controls .primary{flex:1}.qty-input{width:67px;text-align:center}
.cart-panel{background:var(--surface);border:1px solid var(--line);border-radius:22px;padding:20px;box-shadow:var(--shadow);position:sticky;top:14px}
.cart-head{display:flex;align-items:center;justify-content:space-between;gap:8px}.cart-head h2{font-size:23px}
.count{border-radius:20px;background:#e1eee6;color:var(--teal);padding:3px 10px;font-size:13px;font-weight:bold}
.line{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:12px 0;border-bottom:1px solid var(--line)}
.line b,.line small{display:block}.line small{color:var(--muted)}.remove{border:0;background:#f1e8e0;color:#734c3a;border-radius:9px;padding:6px 10px}
.total{display:flex;justify-content:space-between;gap:8px;font-weight:bold;margin:18px 0;font-size:17px}
.table-target{display:block;margin:14px 0 4px}.table-target span{display:block;font-size:13px;color:var(--muted);margin-bottom:5px}.table-target select{width:100%}
#send{width:100%}#message{font-size:14px;color:var(--teal);margin-top:10px;overflow-wrap:anywhere}
.empty{padding:24px 4px;text-align:center;color:var(--muted);font-size:14px}
.mobile-cart,.close-cart,.veil{display:none}
footer{border-top:1px solid var(--line);padding-block:18px;color:var(--muted);font-size:12px}
@media(max-width:850px){
 .workspace{grid-template-columns:1fr;padding-bottom:88px}
 .cart-panel{display:none;position:fixed;z-index:5;top:auto;bottom:0;right:0;left:0;border-radius:22px 22px 0 0;max-height:80dvh;overflow:auto}
 .cart-panel.open{display:flex;flex-direction:column;overflow:hidden;max-height:min(82dvh,720px);padding:16px 16px max(16px,env(safe-area-inset-bottom))}
 .veil.open{display:block;position:fixed;inset:0;background:#10282c80;z-index:4}
 body.cart-open{overflow:hidden}
 .cart-head{flex:none;padding-bottom:10px;border-bottom:1px solid var(--line)}
 #lines{min-height:32px;overflow-y:auto;overscroll-behavior:contain;padding-inline:2px}
 .table-target,.total,#send,#message{flex:none}
 .table-target{padding:10px 0 0}.table-target select{min-height:44px}
 .total{margin:12px 0}
 #send{min-height:48px}
 #message{padding-bottom:4px}
 .mobile-cart.cart-open{display:none}
 .line{align-items:flex-start}.line>div{min-width:0;overflow-wrap:anywhere}
 .close-cart{display:block;border:0;background:#e1eee6;border-radius:9px;padding:6px 12px;color:var(--teal)}
 .mobile-cart{display:block;position:fixed;bottom:12px;left:16px;right:16px;z-index:3;border:0;border-radius:15px;padding:13px;background:var(--teal);color:white;font-weight:bold;box-shadow:0 8px 25px #173d3b50}
}
@media(max-width:480px){
 .top-inner{min-height:54px}.brand b{font-size:16px}.brand small{font-size:9px}.mark{width:30px;height:30px}
 .hero-inner{min-height:170px}.hero-art{opacity:.55;width:135px;left:-20px}.hero-copy{max-width:85%}
 .business-mark{width:46px;height:46px;border-radius:15px}.business-mark svg{width:24px;height:24px}.business-title{gap:10px}
 .grid{grid-template-columns:repeat(2,minmax(0,1fr));gap:9px}.visual{height:93px}.visual svg{width:60px;height:60px}
 .card{border-radius:15px}.card-body{padding:10px;gap:6px}.card h3{font-size:16px}.price{font-size:15px}
 .controls .primary{font-size:13px;padding:9px}.qty-input{width:100%}.search{flex:1 1 100%}
 .tabs{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:7px;overflow:visible;padding:2px 0 14px}
 .tabs button{min-width:0;white-space:normal;min-height:40px;padding:7px 6px;font-size:12px;line-height:1.3}
 .cart-panel.open{right:0;left:0;width:100%;max-height:min(84dvh,760px);border-radius:20px 20px 0 0;padding:14px 14px max(14px,env(safe-area-inset-bottom))}
 .cart-head h2{font-size:20px}.line{gap:6px;padding:10px 0}.line small{font-size:12px}
}
/* Brand roles: cards, controls and borders, selection, page background. */
:root{--brand-primary:#0EA5E9;--brand-secondary:#176E65;--brand-accent:#D6AB67;--brand-background:#F1F5F9;
 --surface:color-mix(in srgb,var(--brand-primary) 8%,var(--brand-background));
 --line:color-mix(in srgb,var(--brand-secondary) 35%,var(--brand-background));--ink:#17202a;--muted:#475569;--teal:var(--brand-secondary);
 --gold:var(--brand-accent);--on-secondary:#fff;--on-accent:#000;--on-primary:#000}
.top{background:var(--brand-secondary)!important;color:var(--on-secondary)}
.hero{background:var(--brand-primary)!important;color:var(--on-primary)}
.hero-copy p,.brand small,.location,.eyebrow,.mark{color:var(--on-primary)}
.mark,.location{border-color:currentColor}
.primary,.mobile-cart{background:var(--brand-secondary);color:var(--on-secondary)}
.tabs button.active,.tabs button:hover,.primary:hover:not(:disabled),.mobile-cart:hover{
 background:var(--brand-accent);color:var(--on-accent);border-color:var(--brand-accent)}
.card:hover,.card:focus-within{border-color:var(--brand-accent)}
.price,.tag,.count,#message{color:var(--brand-secondary)}
.tag,.count,.close-cart{background:color-mix(in srgb,var(--brand-accent) 25%,var(--brand-background))}
select,.qty-input,.search{background:white;color:#000}
button:focus-visible,a:focus-visible,input:focus-visible,select:focus-visible{outline-color:var(--brand-accent)}
body{background:var(--brand-background);color:var(--page-ink,#000)}
.card,.cart-panel,.search,.tabs button:not(.active){color:var(--ink)}
</style>
</head>
<body>
<div class="top"><div class="shell top-inner">
 <div class="brand"><span class="mark" aria-hidden="true">☾</span><div><b>Moon POS</b><small>MOON PLATFORM</small></div></div>
 <span class="location" id="location">المنيو الإلكتروني</span>
</div></div>
<div class="hero"><div class="shell hero-inner">
 <div class="hero-copy"><span class="eyebrow">قائمة الضيافة</span><div class="business-title"><span class="business-mark" id="activity-logo" aria-hidden="true"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M3 10.5 12 4l9 6.5M5.5 9.5V20h13V9.5M9 20v-6h6v6"/></svg></span><h1 id="business">المنيو الإلكتروني</h1></div><p id="table">جاري تحميل القائمة…</p></div>
 <svg class="hero-art" viewBox="0 0 340 250" fill="none" aria-hidden="true">
  <circle cx="157" cy="125" r="104" stroke="var(--brand-accent,#d6ab67)" stroke-width="1.2" opacity=".5"/>
  <circle cx="157" cy="125" r="86" stroke="var(--brand-accent,#d6ab67)" stroke-width="1.5"/>
  <circle cx="157" cy="125" r="65" stroke="var(--brand-accent,#d6ab67)" stroke-width="1" opacity=".7"/>
  <path d="M120 109h64v20c0 23-14 37-32 37s-32-14-32-37z M184 115h9c20 0 20 27 0 27h-12 M114 173h77 M138 100c-12-13 12-15 0-29 M156 100c-12-13 12-15 0-29 M173 100c-12-13 12-15 0-29" stroke="var(--brand-background,#f1f5f9)" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>
  <path d="M46 70v43m-9-43v28q9 15 18 0V70m-9 43v70 M267 65q-15 35-9 59h9v61m0-120v59" stroke="var(--brand-accent,#d6ab67)" stroke-width="2.5" stroke-linecap="round"/>
 </svg>
</div></div>
<main class="shell workspace">
 <div>
  <div class="toolbar"><div><h2>استكشف القائمة</h2><p class="sub">اختر الصنف وأضفه إلى طلبك</p></div>
   <label class="search"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="10" cy="10" r="7"/><path d="m15 15 6 6"/></svg><input id="search" placeholder="ابحث عن صنف" aria-label="ابحث عن صنف"></label>
  </div>
  <nav class="tabs" id="tabs" aria-label="فئات المنيو"></nav>
  <div class="grid" id="products"></div><p class="empty" id="no-results" hidden>ماكو أصناف مطابقة للبحث.</p>
 </div>
 <aside class="cart-panel" id="cart" aria-label="سلة الطلب">
 <div class="cart-head"><h2 id="cart-title">سلة الطلب</h2><span class="count" id="count">0 صنف</span><button class="close-cart" id="close" type="button">إغلاق</button></div>
  <div id="lines"></div><label class="table-target" id="table-target-wrap" hidden><span id="table-help">اختر الطاولة لإرسال الطلب</span><select id="table-target"><option value="">اختر الطاولة</option></select></label><div class="total"><span>الإجمالي</span><span id="total">0 د.ع</span></div>
  <button class="primary" id="send">إرسال الطلب للموظف</button><p id="message" role="status"></p>
 </aside>
</main>
<footer class="shell">Moon POS · Moon Platform</footer>
<div class="veil" id="veil"></div><button class="mobile-cart" id="open" type="button" aria-controls="cart" aria-expanded="false">عرض السلة</button>
<script>
const MENU_BASE='__MENU_BASE__';
const el=id=>document.getElementById(id);
let data, category='الكل', cart=[], key=null, sending=false;
const money=n=>Number(n).toLocaleString('en-US',{maximumFractionDigits:2})+' د.ع';
function node(tag,text,cls){const n=document.createElement(tag);if(text!==undefined)n.textContent=text;if(cls)n.className=cls;return n}
function button(text,fn,cls){const b=node('button',text,cls);b.type='button';b.onclick=fn;return b}
function changed(){key=null;renderCart()}
const cup='<svg viewBox="0 0 100 100" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"><path d="M19 39h53v17c0 18-11 27-26 27S19 74 19 56z M72 43h6c17 0 17 23 0 23h-9 M14 88h67 M33 30c-9-9 9-12 0-22 M49 30c-9-9 9-12 0-22 M65 30c-9-9 9-12 0-22"/></svg>';
const plate='<svg viewBox="0 0 100 100" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round"><circle cx="50" cy="50" r="31"/><circle cx="50" cy="50" r="21"/><path d="M10 17v23m-6-23v14q6 12 12 0V17m-6 23v43 M91 17q-9 14-8 33h8v33"/></svg>';
const gameIcon='<svg viewBox="0 0 100 100" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round"><path d="M24 32q-10 0-15 25l-3 14q-2 15 12 10l18-15h28l18 15q14 5 12-10l-3-14q-5-25-15-25z M23 44v17m-8-8h16"/><circle cx="72" cy="48" r="3"/><circle cx="81" cy="57" r="3"/></svg>';
function visual(i,game=false,img=''){
 const v=node('div',undefined,'visual '+(['','warm','rose'][i%3]));
 v.innerHTML=game?gameIcon:(i%2===0?cup:plate);
 if(img){const photo=node('img');photo.alt='';photo.loading='lazy';photo.src=img;photo.onerror=()=>photo.remove();v.append(photo)}
 return v;
}
function renderCart(){
 el('lines').replaceChildren();
 if(!cart.length)el('lines').append(node('p','سلتك فارغة حالياً.','empty'));
 cart.forEach((item,i)=>{
  const row=node('div',undefined,'line'), info=node('div');
  info.append(node('b',item.name),node('small',item.quantity+' '+(item.game?'دقيقة':'')+' · '+money(item.total)));
  row.append(info,button('حذف',()=>{cart.splice(i,1);changed()},'remove'));el('lines').append(row);
 });
 const total=cart.reduce((s,x)=>s+x.total,0);
 el('total').textContent=money(total);el('count').textContent=cart.length+' صنف';
 el('open').textContent='عرض السلة · '+cart.length+' · '+money(total);
 const tableSelect=el('table-target'), tableCount=Math.max(0,tableSelect.options.length-1), target=targetTableId();
 if(!data?.table_id){
  el('table-target-wrap').hidden=false;
  el('table-help').textContent=tableCount?(target?'الطلب للطاولة المحددة':'اختر الطاولة لإرسال الطلب'):'أضف طاولات من الكاشير حتى تستقبل طلبات المنيو.';
 }else{el('table-target-wrap').hidden=true}
 el('send').disabled=sending||!cart.length||!target;
 el('send').textContent=sending?'جارٍ إرسال الطلب…':!cart.length?'أضف أصنافاً إلى السلة':!target?(tableCount?'اختر طاولة لإرسال الطلب':'لا توجد طاولات متاحة'):'إرسال الطلب للموظف';
}
function targetTableId(){return data?.table_id||Number(el('table-target').value)||null}
function render(){
 const categories=['الكل',...new Set(data.products.map(p=>p.category||'عام'))];
 if(data.games.length)categories.push('الألعاب');
 el('tabs').replaceChildren();
 categories.forEach(c=>{
  const b=button(c,()=>{category=c;render()},c===category?'active':'');
  b.setAttribute('aria-pressed',String(c===category));el('tabs').append(b);
 });
 el('products').replaceChildren();
 const search=el('search').value.trim().toLowerCase();
 let count=0;
 if(category==='الألعاب'){
  data.games.filter(g=>g.name.toLowerCase().includes(search)).forEach(g=>{
   count++;const card=node('article',undefined,'card');card.append(visual(0,true));
   const body=node('div',undefined,'card-body'), minutes=node('input',undefined,'qty-input');
   minutes.type='number';minutes.min=1;minutes.max=1440;minutes.value=60;minutes.setAttribute('aria-label','مدة اللعب بالدقائق');
   body.append(node('span','ألعاب','tag'),node('h3',g.name),node('p',money(g.hourly_rate)+' / ساعة','price'),minutes,
    button(g.available?'إضافة للسلة':'الجهاز مشغول',()=>{
     const m=Number(minutes.value);if(!Number.isInteger(m)||m<1||m>1440)return;
     cart.push({game:g.id,name:g.name,quantity:m,total:Math.round(g.hourly_rate*m/60)});changed();
    },'primary'));
   body.lastChild.disabled=!g.available;card.append(body);el('products').append(card);
  });
 }else{
  data.products.filter(p=>(category==='الكل'||(p.category||'عام')===category)&&
   (p.name+' '+p.description).toLowerCase().includes(search)).forEach((p,i)=>{
   count++;const card=node('article',undefined,'card'), body=node('div',undefined,'card-body');
   card.append(visual(i,false,p.image_url));body.append(node('span',p.category||'عام','tag'),node('h3',p.name));
   if(p.description)body.append(node('p',p.description,'description'));
   const variant=node('select');variant.setAttribute('aria-label','قياس '+p.name);
   p.variants.forEach(v=>{const opt=node('option',v.name);opt.value=v.id;opt.disabled=!v.available;variant.append(opt)});
   if(p.variants.length){body.append(variant);const first=p.variants.find(v=>v.available);if(first)variant.value=first.id}
   const price=node('p',money(p.price)+(p.weight?' / '+p.unit+' غ':''),'price');
   function selected(){return p.variants.find(v=>v.id===Number(variant.value))}
   function updatePrice(){const v=selected();price.textContent=money(v?v.price:p.price)+(p.weight?' / '+p.unit+' غ':'')}
   variant.onchange=updatePrice;updatePrice();body.append(price);
   const qty=node('input',undefined,'qty-input');qty.type='number';qty.min=1;qty.step=1;qty.value=p.weight?p.unit:1;
   qty.setAttribute('aria-label',p.weight?'الوزن بالغرام':'الكمية');
   const add=button('إضافة للسلة',()=>{
    const v=selected(),q=Number(qty.value);
    if(!Number.isFinite(q)||q<=0||(!p.weight&&!Number.isInteger(q))||!(v?v.available:p.available))return;
    const variantId=v?.id||null, lineTotal=(v?v.price:p.price)*q/(p.weight?p.unit:1);
    const existing=cart.find(item=>!item.game&&item.product_id===p.id&&item.variant_id===variantId);
    if(existing){existing.quantity+=q;existing.total=Math.round((existing.total+lineTotal)*100)/100}
    else cart.push({product_id:p.id,variant_id:variantId,quantity:q,name:p.name+(v?' ('+v.name+')':''),total:lineTotal});
    changed();
   },'primary');
   function availability(){add.disabled=p.variants.length?!selected()?.available:!p.available;add.textContent=add.disabled?'غير متوفر':'إضافة للسلة'}
   variant.addEventListener('change',availability);availability();
   const controls=node('div',undefined,'controls');controls.append(qty,add);body.append(controls);card.append(body);el('products').append(card);
  });
 }
 el('no-results').hidden=count!==0;
}
function cartOpen(open){
 el('cart').classList.toggle('open',open);el('veil').classList.toggle('open',open);
 el('open').classList.toggle('cart-open',open);el('open').setAttribute('aria-expanded',String(open));
 document.body.classList.toggle('cart-open',open);
 if(open)el('close').focus();else el('open').focus();
}
el('open').onclick=()=>cartOpen(true);el('close').onclick=()=>cartOpen(false);el('veil').onclick=()=>cartOpen(false);
document.addEventListener('keydown',event=>{if(event.key==='Escape'&&el('cart').classList.contains('open'))cartOpen(false)});
el('table-target').onchange=()=>{el('message').textContent='';renderCart()};
el('search').oninput=()=>{if(data)render()};
el('send').onclick=async()=>{
 if(sending||!cart.length)return;
 sending=true;renderCart();
 if(!key){const bytes=new Uint8Array(16);crypto.getRandomValues(bytes);key=Array.from(bytes,b=>b.toString(16).padStart(2,'0')).join('')}
 try{
  const response=await fetch(MENU_BASE+'/menu/order',{method:'POST',headers:{'Content-Type':'application/json'},
   body:JSON.stringify({request_key:key,table_id:targetTableId(),
    items:cart.filter(x=>!x.game).map(x=>({product_id:x.product_id,variant_id:x.variant_id,quantity:x.quantity})),
    games:cart.filter(x=>x.game).map(x=>({station_id:x.game,minutes:x.quantity}))})});
  const result=await response.json();if(!response.ok)throw Error(result.message||'تعذر الإرسال');
  cart=[];key=null;el('message').textContent='تم إرسال الطلب رقم '+result.id+' للمراجعة.';
 }catch(e){el('message').textContent=e.message||'تعذر الاتصال. أعد المحاولة.'}
 finally{sending=false;renderCart()}
};
(async()=>{try{
 const response=await fetch(MENU_BASE+'/menu/data'+location.search);data=await response.json();
 if(!response.ok)throw Error(data.message);
 if(!data.table_id){
   el('table-target-wrap').hidden=false;
   (data.tables||[]).forEach(t=>{const option=node('option',t.name||('طاولة '+t.table_number));option.value=t.id;el('table-target').append(option)});
 }
 if(data.branding){
   const b=data.branding, root=document.documentElement.style;
   function blend(base,hex,opacity){
     const p=Math.max(0,Math.min(100,opacity))/100;
     const a=base.slice(1).match(/../g), c=hex.slice(1).match(/../g);
     return '#'+a.map((v,i)=>Math.round(parseInt(v,16)*(1-p)+parseInt(c[i],16)*p)
       .toString(16).padStart(2,'0')).join('');
   }
   const background=blend('#ffffff',b.background,b.background_opacity??100);
   const primary=b.primary;
   const surface=blend(background,primary,b.primary_opacity??14);
   const secondary=blend(surface,b.secondary,b.secondary_opacity??100);
   const accent=blend(surface,b.accent,b.accent_opacity??100);
   root.setProperty('--brand-secondary',secondary);root.setProperty('--brand-accent',accent);
    function ink(hex){
      const rgb=hex.slice(1).match(/../g).map(x=>parseInt(x,16)/255)
        .map(x=>x<=.04045?x/12.92:Math.pow((x+.055)/1.055,2.4));
      return .2126*rgb[0]+.7152*rgb[1]+.0722*rgb[2]>.179?'#000':'#fff';
    }
    root.setProperty('--on-primary',ink(primary));root.setProperty('--on-secondary',ink(secondary));
    root.setProperty('--on-accent',ink(accent));root.setProperty('--page-ink',ink(background));
    root.setProperty('--teal',secondary);root.setProperty('--gold',accent);
   root.setProperty('--paper',background);
   root.setProperty('--brand-primary',primary);root.setProperty('--brand-background',background);
   root.setProperty('--surface',surface);
   root.setProperty('--line',secondary);
   root.setProperty('--ink',ink(background));
   root.setProperty('--muted',blend(background,ink(background),68));
   if(b.logo){const mark=document.querySelector('#activity-logo');const img=document.createElement('img');
     img.src='data:image/'+(b.logo.startsWith('/9j/')?'jpeg':'png')+';base64,'+b.logo;
     img.alt=data.business_name;img.style.cssText='width:100%;height:100%;object-fit:contain';mark.replaceChildren(img);}
 }
 el('business').textContent=data.business_name;el('location').textContent=data.table_name||'المنيو العام';
 el('table').textContent=data.table_id?'أهلاً بك، اطلب من طاولتك مباشرة.':'اختر طاولتك من السلة لإرسال الطلب.';
 render();renderCart();
}catch(e){el('message').textContent=e.message||'المنيو غير متاح.';el('send').disabled=true}})();
</script>
</body></html>"""
