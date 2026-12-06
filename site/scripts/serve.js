// A small static file server for previewing and testing the site locally.
// Usage: node scripts/serve.js [port]   (serves public/ on 127.0.0.1)
const fs = require('fs');
const http = require('http');
const path = require('path');

const ROOT = path.join(__dirname, '..', 'public');
const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.txt': 'text/plain; charset=utf-8',
};

/**
 * Find the file a request path stands for.
 *
 * @param {string} urlPath The path part of the request URL.
 * @returns {string|null} The file to send, or null when there is none (or
 *   the path leaves the site folder).
 */
function resolveFile(urlPath) {
  let decoded;
  try {
    decoded = decodeURIComponent(urlPath);
  } catch {
    return null;
  }
  const full = path.normalize(path.join(ROOT, decoded));
  if (full !== ROOT && !full.startsWith(ROOT + path.sep)) return null;
  const candidate = decoded.endsWith('/') ? path.join(full, 'index.html') : full;
  return fs.existsSync(candidate) && fs.statSync(candidate).isFile() ? candidate : null;
}

const port = Number(process.argv[2] || 8788);
http
  .createServer((request, response) => {
    const file = resolveFile(new URL(request.url, 'http://localhost').pathname);
    if (!file) {
      response.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
      response.end('Not found');
      return;
    }
    response.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream' });
    fs.createReadStream(file).pipe(response);
  })
  .listen(port, '127.0.0.1', () => console.log(`Serving public/ at http://127.0.0.1:${port}/`));
