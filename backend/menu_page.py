MENU_HTML = r"""<!doctype html>
<html lang="ar" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Moon POS | المنيو</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#edf2f6;color:#182739;font:16px system-ui,sans-serif}
header,main,footer{max-width:1100px;margin:auto;padding:16px}header{display:flex;align-items:center;justify-content:space-between;gap:12px}
h1,h2,h3,p{margin:0 0 10px}small,.muted{color:#52667c}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:12px}
article,section{background:white;border:1px solid #d4dfe9;border-radius:16px;padding:16px}article{display:flex;flex-direction:column;gap:8px}
button,input,select{font:inherit;border-radius:10px;padding:10px;border:1px solid #b9c9d7}button{background:#087eb9;color:white;cursor:pointer;border:0}
button:disabled{background:#a5b4c1;cursor:default}input,select{background:white;color:inherit;max-width:100%}
.row{display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap}.tabs{display:flex;gap:8px;overflow:auto;margin-bottom:16px}
.tabs button{white-space:nowrap;background:#d9e9f3;color:#18465f}.tabs .active{background:#087eb9;color:white}
section{margin-top:18px}#message{white-space:pre-wrap;margin:10px 0;color:#145379}.line{padding:8px 0;border-bottom:1px solid #d4dfe9}
</style></head><body>
<header><div><strong dir="ltr">Moon POS · Moon Platform</strong><h1 id="business">المنيو الإلكتروني</h1><p class="muted" id="table"></p></div><a href="#cart">السلة</a></header>
<main><div class="tabs" id="tabs"></div><div class="grid" id="products"></div>
<section id="cart"><h2>سلة الطلب</h2><div id="lines"></div><h3 id="total"></h3>
<button id="send">إرسال الطلب للموظف</button><p id="message" role="status"></p></section></main>
<script>
const el=id=>document.getElementById(id);
let data, category='الكل', cart=[], key=null, sending=false;
const money=n=>Number(n).toLocaleString('en-US')+' د.ع';
function node(tag,text){const n=document.createElement(tag);if(text!==undefined)n.textContent=text;return n}
function button(text,fn){const b=node('button',text);b.onclick=fn;return b}
function changed(){key=null;renderCart()}
function renderCart(){
  el('lines').replaceChildren();
  for(const [i,item] of cart.entries()){
    const row=node('div');row.className='line row';
    row.append(node('span',item.name+' × '+item.quantity+' · '+money(item.total)),
      button('حذف',()=>{cart.splice(i,1);changed()}));el('lines').append(row);
  }
  el('total').textContent='الإجمالي '+money(cart.reduce((s,x)=>s+x.total,0));
  el('send').disabled=sending||!cart.length||!data?.table_id;
}
function render(){
  const categories=['الكل',...new Set(data.products.map(p=>p.category||'عام'))];
  if(data.games.length)categories.push('الألعاب');
  el('tabs').replaceChildren();
  for(const c of categories){const b=button(c,()=>{category=c;render()});if(c===category)b.className='active';el('tabs').append(b)}
  el('products').replaceChildren();
  if(category==='الألعاب'){
    for(const game of data.games){
      const card=node('article');card.append(node('h3',game.name),node('p',money(game.hourly_rate)+' / ساعة'));
      const minutes=node('input');minutes.type='number';minutes.min=1;minutes.max=1440;minutes.value=60;
      card.append(minutes,button(game.available?'إضافة طلب لعب':'الجهاز مشغول',()=>{
        const m=Number(minutes.value);if(!game.available||!Number.isInteger(m)||m<1||m>1440)return;
        cart.push({game:game.id,name:game.name,quantity:m,total:Math.round(game.hourly_rate*m/60)});changed();
      }));el('products').append(card);
    }return;
  }
  for(const p of data.products.filter(p=>category==='الكل'||(p.category||'عام')===category)){
    const card=node('article');card.append(node('h3',p.name),node('p',p.description));
    const variant=node('select');
    if(p.variants.length)for(const v of p.variants){const opt=node('option',v.name+' · '+money(v.price));opt.value=v.id;opt.disabled=!v.available;variant.append(opt)}
    if(p.variants.length)card.append(variant);
    const qty=node('input');qty.type='number';qty.min=p.weight?1:1;qty.step=1;qty.value=p.weight?p.unit:1;
    card.append(node('small',p.weight?'الكمية بالغرام، السعر لكل '+p.unit+' غ':'الكمية'),qty);
    const add=button('إضافة للسلة',()=>{
      const v=p.variants.find(v=>v.id===Number(variant.value)), q=Number(qty.value);
      if(!Number.isFinite(q)||q<=0||(!p.weight&&!Number.isInteger(q))||!(v?v.available:p.available))return;
      cart.push({product_id:p.id,variant_id:v?.id||null,quantity:q,name:p.name+(v?' ('+v.name+')':''),
        total:(v?v.price:p.price)*q/(p.weight?p.unit:1)});changed();
    });card.append(add);el('products').append(card);
  }
}
el('send').onclick=async()=>{
  if(sending||!cart.length)return;
  sending=true;renderCart();
  if(!key){const bytes=new Uint8Array(16);crypto.getRandomValues(bytes);key=Array.from(bytes,b=>b.toString(16).padStart(2,'0')).join('')}
  try{
    const response=await fetch('/menu/order',{method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify({request_key:key,table_id:data.table_id,items:cart.filter(x=>!x.game).map(x=>({product_id:x.product_id,variant_id:x.variant_id,quantity:x.quantity})),
      games:cart.filter(x=>x.game).map(x=>({station_id:x.game,minutes:x.quantity}))})});
    const result=await response.json();if(!response.ok)throw Error(result.message||'تعذر الإرسال');
    cart=[];key=null;el('message').textContent='تم إرسال الطلب رقم '+result.id+' للمراجعة.';
  }catch(e){el('message').textContent=e.message||'تعذر الاتصال. أعد المحاولة.'}
  finally{sending=false;renderCart()}
};
(async()=>{try{
  const response=await fetch('/menu/data'+location.search);data=await response.json();
  if(!response.ok)throw Error(data.message);
  el('business').textContent=data.business_name;el('table').textContent=data.table_id?data.table_name:'للطلب امسح رمز الطاولة أو الجهاز.';
  render();renderCart();
}catch(e){el('message').textContent=e.message||'المنيو غير متاح.';el('send').disabled=true}})();
</script></body></html>"""
