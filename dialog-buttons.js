(()=>{const b=[...document.querySelectorAll('button,[role=button],.Focusable')].filter(x=>x.offsetWidth&&x.innerText&&x.innerText.length<40);
return b.map(x=>{const r=x.getBoundingClientRect();return x.innerText.replace(/\s+/g," ")+" @"+[r.x,r.y,r.width,r.height].map(Math.round).join(",")})})()
