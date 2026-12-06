// Lists what still has to be filled in before the site goes live: links
// marked with data-launch have no real address yet. Exits 1 if any is left.
const fs = require('fs');
const path = require('path');

/**
 * Collect the HTML files under a directory.
 *
 * @param {string} directory The directory to walk.
 * @returns {string[]} The paths of every .html file in it.
 */
function htmlFiles(directory) {
  return fs.readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(directory, entry.name);
    if (entry.isDirectory()) return htmlFiles(full);
    return entry.name.endsWith('.html') ? [full] : [];
  });
}

const root = path.join(__dirname, '..', 'public');
const pending = [];
for (const file of htmlFiles(root)) {
  const html = fs.readFileSync(file, 'utf8');
  for (const match of html.matchAll(/data-launch="([^"]+)"/g)) {
    pending.push(`${path.relative(root, file)}: ${match[1]}`);
  }
}
if (pending.length > 0) {
  console.log('Not ready to go live. Links without an address:');
  for (const line of pending) console.log(`  ${line}`);
  process.exit(1);
}
console.log('Every link has an address.');
