import React from "react";
import { createRoot } from "react-dom/client";

function App() {
  return (
    <section>
      <h1>473 Final Project</h1>
      <p>Your application is ready to build.</p>
    </section>
  );
}

const rootElement = document.getElementById("root");
if (!rootElement) {
  throw new Error('Could not find the React root element "#root".');
}

createRoot(rootElement).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>,
);
