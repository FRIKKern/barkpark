// The GROQ queries both sides run, text for text. `ordered: false` means the
// query has no `order()`, so the equality check compares the results as a
// multiset (neither engine promises an order there). Parameters go over the
// wire the same way to both: GET, one `$name=<json>` per parameter.
export const QUERIES = [
  {
    id: 'type-filter',
    label: 'Filter by type',
    query: '*[_type == "movie"]{_id, title, releaseDate}',
    ordered: false,
  },
  {
    id: 'slug-lookup',
    label: 'Slug lookup',
    query: '*[_type == "movie" && slug.current == $slug][0]{_id, title, releaseDate, genres}',
    params: {slug: 'alien'},
  },
  {
    id: 'order-slice',
    label: 'Order + slice',
    query: '*[_type == "person"] | order(name asc) [0...20]{_id, name}',
  },
  {
    id: 'projection',
    label: 'Projection + count()',
    query: '*[_type == "movie"] | order(popularity desc){title, "slug": slug.current, genres, "cast": count(castMembers), "crew": count(crewMembers)}',
  },
  {
    id: 'join',
    label: 'Reference join (->)',
    query: '*[_type == "movie"] | order(popularity desc) [0...5]{title, "director": crewMembers[job == "Director"][0].person->name}',
  },
  {
    id: 'join-nested',
    label: 'Nested array + join',
    query: '*[_type == "movie" && "Drama" in genres] | order(title asc){title, "cast": castMembers[0...3]{characterName, "actor": person->name}}',
  },
  {
    id: 'count',
    label: 'count()',
    query: '{"movies": count(*[_type == "movie"]), "people": count(*[_type == "person"]), "screenings": count(*[_type == "screening"])}',
  },
  {
    id: 'text-match',
    label: 'Text match',
    query: '*[_type == "person" && name match "jo*"] | order(name asc){_id, name}',
  },
  {
    id: 'reverse-refs',
    label: 'references() subquery',
    query: '*[_type == "person" && count(*[_type == "movie" && references(^._id)]) > 1] | order(name asc){name, "movies": count(*[_type == "movie" && references(^._id)])}',
  },
  {
    id: 'doc-by-id',
    label: 'Whole document by _id',
    query: '*[_id == $id][0]',
    params: {id: 'movie_10681'},
  },
]

// Keys the import cannot carry over: each side stamps its own revision and
// write times. They are removed from BOTH results before the equality check.
export const IGNORED_KEYS = ['_rev', '_createdAt', '_updatedAt']
