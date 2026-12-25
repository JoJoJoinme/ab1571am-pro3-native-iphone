(() => {
  const prefix = 'helious-reservation/'
  let busy = false
  async function api(payload) {
    if (window.heliousNative) return window.webkit.messageHandlers.studioBLE.postMessage({op:'cdk',payload})
    const res = await fetch('/pro3/api/cdk',{method:'POST',headers:{'Content-Type':'application/json'},
      credentials:'omit',redirect:'error',cache:'no-store',signal:AbortSignal.timeout(12000),body:JSON.stringify(payload)})
    return res.json()
  }
  async function authorize(route) {
    if (busy) return false
    busy=true
    const dlg=document.createElement('dialog')
    dlg.className='hel-cdk'
    dlg.innerHTML='<form><h2>免费内测</h2><p>仅使用随测试发放的免费 CDK，无需购买。中断后请先复核。</p><label>免费测试码<input autocomplete="off" spellcheck="false" required maxlength="64" placeholder="CDK-…"></label><p role="status"></p><div><button type="button">取消</button><button type="submit">验证并继续</button></div></form>'
    const input=dlg.querySelector('input'),status=dlg.querySelector('[role=status]')
    const [cancel,submit]=dlg.querySelectorAll('button')
    document.body.append(dlg)
    try {
      return await new Promise(resolve=>{
        cancel.onclick=()=>resolve(false)
        dlg.oncancel=e=>{e.preventDefault();if(!submit.disabled)resolve(false)}
        dlg.querySelector('form').onsubmit=async e=>{
          e.preventDefault()
          if(submit.disabled||submit.hidden)return
          const code=input.value.trim().toUpperCase().replace(/[-\s]/g,'')
          if(!/^CDK[A-Z2-7]{32}$/.test(code)){status.textContent='请检查授权码格式。';return}
          cancel.disabled=submit.disabled=true
          status.textContent='正在核对测试授权…'
          try {
            const nonce=crypto.randomUUID().replaceAll('-','')
            const name=prefix+nonce
            localStorage.setItem(name,'pending')
            if(localStorage.getItem(name)!=='pending')throw Error()
            const a=await api({action:'reserve',code,nonce,platform:window.heliousNative?'ios':'web'})
            if(!a.ok){
              localStorage.removeItem(name)
              status.textContent=({empty:'没有剩余次数，请核对占用记录。',disabled:'授权码已停用。',denied:'授权码无效。'})[a.error]||'无法授权，请稍后再试。'
              return
            }
            if(a.nonce!==nonce||a.state!=='held'||!/^[a-f0-9]{64}$/.test(a.license))throw Error()
            const value=JSON.stringify({nonce,route,license:a.license})
            localStorage.setItem(name,value)
            if(localStorage.getItem(name)!==value)throw Error()
            resolve(nonce)
          } catch {
            status.textContent='授权结果未确认，已停止写入。请联系管理员核对用量。'
            submit.hidden=true
          } finally {cancel.disabled=submit.disabled=false}
        }
        dlg.showModal()
        input.focus()
      })
    } finally {input.value='';dlg.close();dlg.remove();busy=false}
  }
  function bind(nonce,target,device=''){
    const name=prefix+nonce
    const receipt=JSON.parse(localStorage.getItem(name))
    if(receipt.nonce!==nonce||!target)throw Error('授权记录不可用')
    localStorage.setItem(name,JSON.stringify({...receipt,target,device}))
  }
  async function flush(){
    try{
      for(const name of Object.keys(localStorage).filter(k=>k.startsWith(prefix))){
        const raw=localStorage.getItem(name)
        if(!raw||raw==='pending')continue
        const r=JSON.parse(raw)
        if(!r.verified)continue
        const a=await api({action:'confirm',license:r.license,nonce:r.nonce})
        if(a.ok&&a.state==='used'&&a.nonce===r.nonce)localStorage.removeItem(name)
      }
    }catch{}
  }
  function confirm(route,target,device=''){
    if(!target)return
    try{
      for(const name of Object.keys(localStorage).filter(k=>k.startsWith(prefix))){
        const raw=localStorage.getItem(name)
        if(!raw||raw==='pending')continue
        const r=JSON.parse(raw)
        if(r.route!==route||r.target!==target||r.device!==device||r.verified)continue
        localStorage.setItem(name,JSON.stringify({...r,verified:true}))
        void flush()
        break
      }
    }catch{}
  }
  window.heliousCDK={authorize,bind,confirm}
  window.addEventListener('online',flush)
  void flush()
})()
