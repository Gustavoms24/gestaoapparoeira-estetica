import type{Vehicle,Service}from'./data';
export function makeDemo(day:string){
 const now=Date.parse(day+'T15:00:00Z'),h=3600000;
 const services:Service[]=[{name:'Lavagem detalhada',cents:15000},{name:'Polimento técnico',cents:45000},{name:'Higienização interna',cents:28000},{name:'Lavagem simples',cents:5000}];
 const cars=['Toyota Corolla','Jeep Compass','Honda Civic','Volkswagen Polo','Hyundai HB20','Fiat Toro','Chevrolet Onix'];
 const clients=['Cliente exemplo A','Cliente exemplo B','Cliente exemplo C','Cliente exemplo D','Cliente exemplo E'];
 const plates=['DEM-0A01','DEM-0A02','DEM-0A03','DEM-0A04','DEM-0A05','DEM-0A06','DEM-0A07'];
 const orders:Vehicle[]=[];
 const create=(i:number,status:number,entry:number,delivery?:number):Vehicle=>{const items=[services[i%4],...(i%5===0?[services[3]]:[])].map(x=>({...x}));return {id:'demo-'+i,model:cars[i%cars.length],plate:plates[i%plates.length],client:clients[i%clients.length],customerId:'demo-customer-'+(i%clients.length),items,service:items.map(x=>x.name).join(' · '),cents:items.reduce((s,x)=>s+x.cents,0),status,entry,...(status>=1?{start:entry+15*60000}:{}),...(status>=2?{finish:entry+45*60000,quality:true}:{}),...(delivery===undefined?{}:{delivery})}};
 for(let i=0;i<4;i++)orders.push(create(i,[0,1,1,2][i],now-(i+1)*h));
 for(let i=4;i<19;i++){const offset=i<7?0:1+Math.floor((i-7)/2),delivery=now-offset*24*h-(i%3+1)*h;orders.push(create(i,3,delivery-2*h,delivery))}
 return {now,orders};
}
