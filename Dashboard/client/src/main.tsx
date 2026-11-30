import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import './index.css';
import App from './App';

// Set the theme before first paint to avoid a flash.
const saved = (() => { try { return localStorage.getItem('ea-theme'); } catch { return null; } })();
document.documentElement.dataset.theme = saved ?? 'dark';

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
);
