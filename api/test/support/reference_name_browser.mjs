// Drives Chrome for reference_name_browser_test.exs.
import { drive, holdAnswers, readAll, visit } from './studio_page.mjs';

const NAME = 'bp-reference-picker .ref-selected-title';

const name = async (page) => ({ name: (await page.locator(NAME).textContent()).trim() });

let first;

await drive({
  acts: {
    // Opens the document while the name of what its field points at is on the
    // way: the answer that names `title` is held.
    async openOnASlowLine({ page, origin, path, id, title }) {
      const address = new RegExp(`/v1/data/.*${id}`);
      first = await holdAnswers(page, address, (text) => text.includes(title));
      await visit(page, origin + path);
      await page.locator(NAME).waitFor();
      await first.came;
      return name(page);
    },

    async change({ page, words, title }) {
      await page.locator('.bp-ref-selected-wrap').getByRole('button', { name: 'Change' }).click();
      await page.locator('.bp-ref-search-input').click();
      await page.keyboard.type(words);
      await page.locator('.bp-ref-dropdown-item').filter({ hasText: title }).click();
      await page.locator(NAME).waitFor();
      return name(page);
    },

    async firstAnswerComes({ page }) {
      first.letGo();
      await readAll(page);
      return name(page);
    },

    async openAgain({ page, title }) {
      await page.reload({ waitUntil: 'domcontentloaded' });
      await page.locator('[data-phx-main].phx-connected').waitFor();
      await page.locator(NAME).filter({ hasText: title }).waitFor();
      await readAll(page);
      return name(page);
    }
  }
});
