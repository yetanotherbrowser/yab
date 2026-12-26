// A page that swaps emojis for pictures of them (the Twemoji library,
// WordPress) writes each <img class="emoji"> with no size and sizes it from
// a stylesheet. Until that stylesheet applies, a 72 px picture stands at its
// own size, several times the text, stretched on a Retina screen. This is the
// size of the text at no weight (:where), so a page's rule that names the
// picture or every img wins, and so do width and height attributes. An
// adopted sheet, since a strict Content-Security-Policy refuses a <style>.
(() => {
  if (!['text/html', 'application/xhtml+xml'].includes(document.contentType)) return;
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(':where(img.emoji, img.wp-smiley):where([src*="/72x72/"], [src*="/svg/"]):where(:not([width], [height])) { width: 1em; height: 1em; }');
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
})();
