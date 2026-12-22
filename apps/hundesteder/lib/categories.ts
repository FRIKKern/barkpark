/**
 * Category → icon and Norwegian label. Icons live in `public/icons/` and are
 * shown with <img>, so their `currentColor` strokes draw black. A category
 * without an entry gets the paw icon and its raw name.
 */

export type IconName =
  | "cafe"
  | "bowl"
  | "restaurant"
  | "bar"
  | "trail"
  | "pin"
  | "paw";

const CATEGORY_ICON: Record<string, IconName> = {
  Café: "cafe",
  Cafe: "cafe",
  "Food hall": "bowl",
  Restaurant: "restaurant",
  Bar: "bar",
  Park: "trail",
  Beach: "trail",
  Sight: "pin",
};

/** Light Norwegianisation of the English category values in the data. The raw
 * value is kept as the canonical filter key; this is display-only. */
const CATEGORY_LABEL_NO: Record<string, string> = {
  Café: "Kafé",
  Cafe: "Kafé",
  "Food hall": "Mathall",
  Restaurant: "Restaurant",
  Bar: "Bar",
  Park: "Park",
  Beach: "Strand",
  Sight: "Severdighet",
};

export function iconForCategory(category?: string): IconName {
  if (!category) return "paw";
  return CATEGORY_ICON[category] ?? "paw";
}

export function iconPath(category?: string): string {
  return `/icons/${iconForCategory(category)}.svg`;
}

export function categoryLabel(category?: string): string {
  if (!category) return "Sted";
  return CATEGORY_LABEL_NO[category] ?? category;
}
