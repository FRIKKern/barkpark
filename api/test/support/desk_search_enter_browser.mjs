// Drives Chrome for desk_search_enter_browser_test.exs.
import { answerHeld, asked, drive, hold, letGo, settled, visit } from './studio_page.mjs';

const BOX = '#desk-search-input';
const HIT = '#desk-search-options [role="option"]';
const TITLE = '#editor-form [name="doc[title]"]';

// What a person sees: the search with its hits and the lit one, or the
// document that is open.
const shown = (page) => page.evaluate(([hit, titleField]) => {
  const title = (el) => el.querySelector('.dk-row-title').textContent.trim();
  const hits = [...document.querySelectorAll(hit)];
  const field = document.querySelector(titleField);
  return {
    searching: document.getElementById('dk-search-dialog').open,
    hits: hits.map(title),
    lit: hits.filter((el) => el.getAttribute('aria-selected') === 'true').map(title),
    opened: field && field.value,
    at: decodeURIComponent(location.pathname)
  };
}, [HIT, TITLE]);

const hits = (page, titles) => page.waitForFunction(([hit, wanted]) => {
  const now = [...document.querySelectorAll(`${hit} .dk-row-title`)].map((el) => el.textContent.trim());
  return JSON.stringify(now) === JSON.stringify(wanted);
}, [HIT, titles]);

await drive({
  acts: {
    async open({ page, origin, path }) {
      await visit(page, origin + path);
      await settled(page);
    },

    async search({ page, text, titles }) {
      await page.locator('[data-desk-search-open]').click();
      await page.locator(BOX).click();
      await page.keyboard.type(text);
      await hits(page, titles);
      await settled(page);
      return shown(page);
    },

    async press({ page, key }) {
      await page.locator(BOX).press(key);
      await settled(page);
      return shown(page);
    },

    // Another letter, and Enter while the hits on the screen are still those
    // for the letters before it: the server has searched again, and its answer
    // is on the way.
    async enterBeforeTheNewHits({ page, letter }) {
      const before = await shown(page);
      const searches = await asked(page, 'desk-search');
      const opens = await asked(page, 'desk-search-open');
      await hold(page);
      await page.locator(BOX).press(letter);
      await answerHeld(page, 'desk-search', searches);
      const atEnter = await shown(page);
      await page.locator(BOX).press('Enter');
      await answerHeld(page, 'desk-search-open', opens);
      await letGo(page);
      // One of the two: a document is opened, or the new hits are drawn.
      await page.waitForFunction(([hit, path, count]) =>
        decodeURIComponent(location.pathname) !== path
          || (document.getElementById('dk-search-dialog').open
            && document.querySelectorAll(hit).length !== count),
      [HIT, before.at, before.hits.length]);
      if ((await shown(page)).at !== before.at) await page.locator(TITLE).waitFor();
      await settled(page);
      return { atEnter, after: await shown(page) };
    },

    async enter({ page, title }) {
      await page.locator(BOX).press('Enter');
      await page.waitForFunction(([titleField, wanted]) => {
        const field = document.querySelector(titleField);
        return field && field.value === wanted;
      }, [TITLE, title]);
      await settled(page);
      return shown(page);
    }
  }
});
