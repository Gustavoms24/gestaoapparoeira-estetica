// Generate install icons from the exact logo used by the application header.
import sharp from 'sharp';
import { mkdir } from 'node:fs/promises';
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
const root=new URL('../',import.meta.url);
const source=fileURLToPath(new URL('src/logo-aroeira.webp',root));
const dir=new URL('public/icons/',root);
await mkdir(dir,{recursive:true});
const bg={r:17,g:17,b:20,alpha:1};
const variants=[
 ['aroeira-32-v1.png',32,.94],
 ['aroeira-180-v1.png',180,.84],
 ['aroeira-192-v1.png',192,.84],
 ['aroeira-512-v1.png',512,.84],
 ['aroeira-maskable-1024-v1.png',1024,.65]
];
for(const [name,size,scale] of variants){
 const inner=Math.floor(size*scale);
 const logo=await sharp(source).resize(inner,inner,{fit:'contain',background:{r:0,g:0,b:0,alpha:0}}).png().toBuffer();
 const target=fileURLToPath(new URL(name,dir));
 const composited=await sharp({create:{width:size,height:size,channels:3,background:bg}})
  .composite([{input:logo,gravity:'centre'}]).png().toBuffer();
 await sharp(composited).flatten({background:bg}).removeAlpha().png({palette:false}).toFile(target);
 const meta=await sharp(target).metadata();
 assert.equal(meta.format,'png');assert.equal(meta.width,size);assert.equal(meta.height,size);assert.equal(meta.hasAlpha,false);
 console.log('Aroeira icon verified: '+name+' ('+size+'x'+size+')');
}

// Stable versioned RGB JPEG for the commercial PDF layout.
const docLogo=fileURLToPath(new URL('aroeira-document-v1.jpg',dir));await sharp(source).resize(220,220,{fit:'contain',background:{r:0,g:0,b:0,alpha:0}}).extend({top:10,bottom:10,left:10,right:10,background:bg}).flatten({background:bg}).removeAlpha().jpeg({quality:88,chromaSubsampling:'4:4:4'}).toFile(docLogo);const dm=await sharp(docLogo).metadata();assert.equal(dm.width,240);assert.equal(dm.height,240);assert.equal(dm.channels,3);assert.equal(dm.format,'jpeg');console.log('Aroeira document logo verified.');
