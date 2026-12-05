import type{VehicleCategory}from'./pricing-model';
// Foundation types only. Writes will be implemented through restricted RPCs in cycles 2 and 3.
export type Customer={id:string;name:string;phone:string|null;active:boolean;revision:number;created_at:string;updated_at:string};
export type RegisteredVehicle={id:string;customer_id:string|null;plate:string;plate_key:string;model:string;brand:string|null;color:string|null;category?:VehicleCategory|null;active:boolean;revision:number;created_at:string;updated_at:string};
export type CatalogService={id:string;name:string;description:string|null;default_cents:number;moto_cents?:number|null;small_cents?:number|null;medium_cents?:number|null;active:boolean;revision:number;created_at:string;updated_at:string};
export type OrderRegistryLinks={customer_id:string|null;vehicle_id:string|null};
export type OrderServiceCatalogLink={order_id:string;line_position:number;service_id:string};
