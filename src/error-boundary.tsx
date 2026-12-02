import React from'react';
export class AppErrorBoundary extends React.Component<{children:React.ReactNode},{failed:boolean}>{
 state={failed:false};
 static getDerivedStateFromError(){return {failed:true}}
 render(){return this.state.failed?<div className="auth-screen" role="alert"><h1>Aroeira Gestão</h1><p>O aplicativo encontrou uma falha inesperada. Reabra a página para recuperar a sessão e consultar os registros salvos.</p><button className="primary" onClick={()=>window.location.reload()}>Reabrir aplicativo</button></div>:this.props.children}
}
