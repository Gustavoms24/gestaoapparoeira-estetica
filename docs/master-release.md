# Revisão Master — 0.2.1-alpha
Refatoração de entrada, detalhes, temas, componentes compartilhados; remoção da antiga persistência demo local; proteção de duplo clique de recebimento. Regras de negócio e banco preservados.
Dependências: lockfile v3 gerado no preview da Vercel, auditado com npm audit em 02/12/2026: 0 vulnerabilidades conhecidas após atualizar @supabase/supabase-js para 2.120.0. npm ci no build. Isso não garante ausência de vulnerabilidades futuras. Executar npm run audit:dependencies periodicamente.
Testes: sete suítes SQL em transações revertidas, TypeScript, verificações estáticas e testes operacionais no build. Conferir cabeçalhos e ícones no domínio publicado.
Pendências externas: repositório privado, proteção contra senhas vazadas (plano), backup externo e restore isolado, testes autenticados em dois dispositivos reais e cinco temas em iPhone/Safari. Não considerar validação estática como teste de navegador. Caixa permanece com semântica atual até reunião.
