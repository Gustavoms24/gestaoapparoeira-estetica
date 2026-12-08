import{jpegDataUri}from'./inventory-model';
// Decode only a bounded local image and re-encode; never persist original file or EXIF.
export async function compressProductPhoto(file:File,evidence=false):Promise<string>{
 if(file.size<=0||file.size>20*1024*1024||!/^image\//.test(file.type))throw Error('Selecione uma imagem de até 20 MB.');
 const url=URL.createObjectURL(file);try{
 const image=new Image();image.src=url;await image.decode();if(!image.naturalWidth||!image.naturalHeight||image.naturalWidth*image.naturalHeight>60_000_000)throw Error('Imagem muito grande.');
 const canvas=document.createElement('canvas'),ctx=canvas.getContext('2d');if(!ctx)throw Error('Não foi possível processar a foto.');
 for(const size of evidence?[1280,960,640]:[640,480,320]){const scale=Math.min(1,size/Math.max(image.naturalWidth,image.naturalHeight));canvas.width=Math.max(1,Math.round(image.naturalWidth*scale));canvas.height=Math.max(1,Math.round(image.naturalHeight*scale));ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height);ctx.drawImage(image,0,0,canvas.width,canvas.height);for(const quality of [.82,.65,.45]){const uri=canvas.toDataURL('image/jpeg',quality),data=uri.split(',')[1];if(uri.startsWith(jpegDataUri(''))&&data&&data.length<=(evidence?533332:213332))return data}}
 throw Error('Não foi possível reduzir a imagem. Selecione outra foto.');
 }catch(e){throw Error(e instanceof Error&&e.message==='Imagem muito grande.'?e.message:'Não foi possível preparar a imagem. Tente uma foto JPEG ou PNG.')}finally{URL.revokeObjectURL(url)}
}
