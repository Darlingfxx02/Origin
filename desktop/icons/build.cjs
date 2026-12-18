// Run on macOS with Node.js 22+ and sharp. Rebuilds the native icon resources.
async function build() {
 const fs=require('node:fs'),path=require('node:path'),os=require('node:os')
 const {execFileSync}=require('node:child_process'),sharp=require('sharp')
 const files=__dirname, root=path.resolve(files,'../..')
 const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'origin-icons-'))
 const fmt=(n)=>Number(n.toFixed(2))
 const svg=(body)=>`<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n${body}\n</svg>`
 const stops=s=>s.map(([t,c,a=1])=>`<stop offset="${t}" stop-color="#${c}" stop-opacity="${a}"/>`).join('')
 const linear=(key,values,axis='x1="0%" y1="0%" x2="0%" y2="100%"')=>`<linearGradient id="${key}" ${axis}>${stops(values)}</linearGradient>`
 const radial=(key,settings,values)=>`<radialGradient id="${key}" ${settings}>${stops(values)}</radialGradient>`
 // The Origin waveform. Heights are aligned on the same baseline through the optical center.
 const bars=(platform,compact=false)=>{
   const mac=platform==='mac'
   const xStep=compact?142:mac?126:135
   const widths=compact?103:mac?88:94
   const scale=mac?1:1.04
   const d=[214,454,608,350,164]
   return d.map((height,i)=>{
     let x=512+(i-2)*xStep,y=512+(i===0?8:i===4?0:-1)
     const h=fmt((compact?height+28:height)*scale)
     const rect=(pad,dy,paint,attr='')=>`<rect x="${fmt(x-widths/2+pad)}" y="${fmt(y-h/2+pad+dy)}" width="${widths-2*pad}" height="${fmt(h-2*pad)}" rx="${widths/2-pad}" fill="${paint}" ${attr}/>`
     const transform=`rotate(14 ${x} ${y})`
     if(platform==='flat') return `<g transform="${transform}">${rect(0,0,'#e1ff12')}</g>`
     if(!mac) return `<g transform="${transform}">${rect(0,0,'url(#wave)')}</g>`
     return `<g transform="${transform}">
       ${rect(0,2,'url(#rim)')}
       ${rect(3,0,'url(#wave)')}
       ${rect(3,0,'url(#curve)')}
       ${rect(5,0,'none','stroke="url(#light)" stroke-width="3"')}
       ${rect(10,0,'url(#cap)')}
     </g>`
   }).join('\n')
 }
 const frame='M 376 100 H 648 C 737 100 774 106 813 127 C 849 145 879 175 897 211 C 918 250 924 287 924 376 V 648 C 924 737 918 774 897 813 C 879 849 849 879 813 897 C 774 918 737 924 648 924 H 376 C 287 924 250 918 211 897 C 175 879 145 849 127 813 C 106 774 100 737 100 648 V 376 C 100 287 106 250 127 211 C 145 175 175 145 211 127 C 250 106 287 100 376 100 Z'
 const mac=svg(`<defs>
  <path id="tile" d="${frame}"/>
  <clipPath id="mask"><path d="${frame}"/></clipPath>
  ${linear('base',[[0,'3f4149'],[.28,'24262c'],[.7,'101114'],[1,'191b21']])}
  ${radial('halo','cx="48%" cy="43%" r="52%"',[[0,'e7fa53',.18],[.57,'a0b92e',.06],[1,'858e1f',0]])}
  ${radial('topleft','cx="21%" cy="-6%" r="64%"',[[0,'e8efff',.26],[1,'cad6ff',0]])}
  ${linear('edge',[[0,'ffffff',.72],[.17,'e7effe',.3],[.35,'d3dcf9',.04],[.7,'e9edff',.04],[.87,'e5edff',.22],[1,'ffffff',.43]],'x1="22%" y1="0%" x2="78%" y2="100%"')}
  ${linear('wave',[[0,'f7ff81'],[.2,'edff31'],[.45,'e3ff0b'],[.72,'d4ff16'],[.94,'bafd28'],[1,'d2ff5b']])}
  ${linear('rim',[[0,'ffffd8'],[.21,'ddfc46'],[.48,'b6d02f'],[.87,'98c135'],[1,'9ed02a']])}
  ${linear('curve',[[0,'ffffff',.68],[.06,'ffffff',.16],[.27,'fffe76',.08],[.76,'b8de1c',.015],[.92,'76a915',.16],[1,'eeff86',.55]],'x1="0%" y1="0%" x2="100%" y2="0%"')}
  ${linear('light',[[0,'ffffff',.88],[.19,'ffffff',.1],[.63,'ffffff',0],[.85,'ffffff',.07],[1,'ffffd4',.63]],'x1="9%" y1="0%" x2="91%" y2="100%"')}
  ${radial('cap','cx="45%" cy="0%" r="58%"',[[0,'ffffff',.38],[.56,'ffffff',0]])}
  <filter id="soft" x="-80%" y="-80%" width="260%" height="260%"><feGaussianBlur stdDeviation="13"/></filter>
  <filter id="bounce" x="-60%" y="-60%" width="220%" height="220%"><feGaussianBlur stdDeviation="33"/></filter>
  <g id="mark">${bars('mac')}</g>
 </defs>
 <g transform="translate(0 11)" filter="url(#soft)" opacity=".37"><path d="${frame}"/></g>
 <path d="${frame}" fill="url(#base)"/>
 <g clip-path="url(#mask)">
   <path d="${frame}" fill="url(#topleft)"/>
   <path d="${frame}" fill="url(#halo)"/>
   <path d="${frame}" stroke="url(#edge)" stroke-width="13" fill="none" filter="url(#soft)"/>
   <path d="${frame}" stroke="url(#edge)" stroke-width="7" fill="none"/>
   <g filter="url(#bounce)" opacity=".18"><use href="#mark"/></g>
   <g transform="translate(0 14)" filter="url(#soft)" opacity=".74">${bars('flat').replaceAll('#e1ff12','#030407')}</g>
   <use href="#mark"/>
 </g>`.replaceAll(' href=', ' xmlns:xlink="http://www.w3.org/1999/xlink" xlink:href='))
 const windows=compact=>svg(`<defs>
  ${linear('disc',[[0,'555966'],[.32,'292c35'],[.6,'10111a'],[1,'30323f']],'x1="28%" y1="0%" x2="75%" y2="100%"')}
  ${linear('edge',[[0,'808491'],[.52,'222430'],[1,'06070c']])}
  ${linear('wave',[[0,'fcff49'],[.42,'eaff05'],[1,'b3fc0f']],'gradientUnits="userSpaceOnUse" x1="380" y1="175" x2="620" y2="849"')}
  ${linear('shine',[[0,'ffffff',.22],[.36,'ffffff',0],[1,'ffffff',0]],'x1="0%" y1="0%" x2="88%" y2="94%"')}
 </defs>
 <circle cx="512" cy="512" r="${compact?499:467}" fill="url(#edge)"/>
 <circle cx="512" cy="507" r="${compact?489:459}" fill="url(#disc)"/>
 ${compact?'':`<path d="M512 507 L130 253 A459 459 0 0 1 381 67 Z M512 507 L894 761 A459 459 0 0 1 643 947 Z" fill="url(#shine)"/>
 <circle cx="512" cy="507" r="397" stroke="#fff" stroke-opacity=".14" stroke-width="6" fill="none"/>
 <circle cx="512" cy="507" r="369" stroke="#fff" stroke-opacity=".12" stroke-width="5" fill="none"/>`}
 ${bars('windows',compact)}`)
 const png=async(source,size)=>sharp(Buffer.from(source),{density:144}).resize(size,size,{kernel:'lanczos3'}).png().toBuffer()
 const mkico=(records)=>{
    const dir=Buffer.alloc(6+16*records.length)
    dir.writeUInt16LE(1,2);dir.writeUInt16LE(records.length,4)
    let offset=dir.length
    records.forEach(({size,image},i)=>{
      const p=6+16*i
      dir[p]=dir[p+1]=size===256?0:size
      dir.writeUInt16LE(1,p+4);dir.writeUInt16LE(32,p+6)
      dir.writeUInt32LE(image.length,p+8);dir.writeUInt32LE(offset,p+12)
      offset+=image.length
    })
    return Buffer.concat([dir,...records.map(r=>r.image)])
 }
 const set=path.join(tmp,'Origin.iconset')
 fs.mkdirSync(set)
 const master=await png(mac,1024)
 for(const n of [16,32,128,256,512])for(const scale of [1,2]){
    await sharp(master).resize(n*scale).png().toFile(path.join(set,`icon_${n}x${n}${scale===2?'@2x':''}.png`))
 }
 execFileSync('iconutil',['--convert','icns','-o',path.join(root,'macOS/Origin.icns'),set])
 const icons=[]
 for(const size of [16,20,24,30,32,36,40,48,60,64,72,80,96,128,256]){
    const image=await png(windows(size<=32),size)
    icons.push({image,size})
 }
 fs.writeFileSync(path.join(root,'windows/Origin.ico'),mkico(icons))
 fs.writeFileSync(path.join(files,'Origin-Windows.png'),icons.at(-1).image)
 await sharp(path.join(files,'YandexMusic.svg'),{density:160}).resize(160).png().toFile(path.join(root,'desktop/assets/YandexMusic.png'))
 if(process.env.ORIGIN_PREVIEW){
    const toPath=name=>path.join(process.env.ORIGIN_PREVIEW,name)
    fs.writeFileSync(toPath('mac-master.png'),master)
    const layers=[]
    for(const [i,img] of [master,icons.at(-1).image].entries())for(const [j,size] of [216,64,32,16].entries()){
       const input=await sharp(img).resize(size).png().toBuffer()
       layers.push({input,top:j===0?10:230+Math.round((64-size)/2),left:246*i+[15,48,136,192][j]})
    }
    await sharp({create:{width:492,height:314,channels:4,background:'#737886'}}).composite(layers).png().toFile(toPath('platforms.png'))
 }
 fs.rmSync(tmp,{recursive:true})
}
build().catch(e=>{console.error(e);process.exitCode=1})
