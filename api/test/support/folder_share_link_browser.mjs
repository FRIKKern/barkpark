// Drives Chrome for folder_share_link_browser_test.exs.
import { drive, holdAnswers, readAll, visit } from './studio_page.mjs';

const TITLE = '.bp-ae-inspector-title';

// The panel of the open folder: whose it is, and the link it offers to copy.
const panel = (page) => page.evaluate((title) => ({
  folder: document.querySelector(title).textContent.trim(),
  link: document.querySelector('.bp-ae-share-row').hidden
    ? null : document.querySelector('.bp-ae-share-url').value
}), TITLE);

async function openFolder(page, folder) {
  await page.locator('.bp-ae-collections').getByRole('button', { name: folder, exact: true }).click();
  await page.locator(TITLE).filter({ hasText: folder }).waitFor();
}

await drive({
  acts: {
    async open({ page, origin, path }) {
      await visit(page, origin + path);
      await page.locator('.bp-ae-collections').waitFor();
      await readAll(page);
    },

    async folder({ page, folder }) {
      await openFolder(page, folder);
      await readAll(page);
      return panel(page);
    },

    // Asks for a link in the open folder and opens another folder before the
    // answer is in.
    async shareAndGoTo({ page, folder }) {
      const share = await holdAnswers(page, '**/collections/*/share');
      await page.locator('.bp-ae-share-create').click();
      const status = await share.came;
      await openFolder(page, folder);
      share.letGo();
      await readAll(page);
      return { status, ...await panel(page) };
    },

    // Somebody who is not signed in opens the link.
    async follow({ context, link }) {
      const visitor = await context.browser().newContext();
      const answer = await visitor.request.get(link);
      const { result } = await answer.json();
      await visitor.close();
      return { status: answer.status(), folder: result?.collection?.title ?? null };
    }
  }
});
