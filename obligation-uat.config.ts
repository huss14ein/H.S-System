import {defineConfig} from 'vite';import react from '@vitejs/plugin-react';
export default defineConfig({plugins:[react()],build:{rollupOptions:{input:'obligation-uat.html'},outDir:'dist-obligation-uat'}});
