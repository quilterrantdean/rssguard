# Qt Public Suffix

Qt Public Suffix is a small Qt-based helper for working with the
[Public Suffix List](https://publicsuffix.org/). It provides functionality
similar to the former `QUrl::topLevelDomain()` API, without depending on Qt
private headers.

The library can answer questions such as:

- Is `co.uk` a public suffix?
- What is the public suffix of `feeds.bbc.co.uk`?
- What is the registrable domain, also known as eTLD+1, of `feeds.bbc.co.uk`?

## Features

- Uses Qt types and normalization helpers.
- Supports exact, wildcard, and exception Public Suffix List rules.
- Converts generated rules to ASCII/ACE form and normalizes runtime input with
  `QUrl::toAce()`.
- Ships with generated C++ data, so no runtime network access is required.
- Includes a Python generator for refreshing data from the official list.

## API

Include `publicsuffix.h` and use the `PublicSuffix` namespace:

```cpp
#include "publicsuffix.h"

PublicSuffix::isEffectiveTld("co.uk");             // true
PublicSuffix::topLevelDomain("feeds.bbc.co.uk");   // ".co.uk"
PublicSuffix::registrableDomain("feeds.bbc.co.uk"); // "bbc.co.uk"
```

Available functions:

- `bool PublicSuffix::isEffectiveTld(const QString& domain)`
- `QString PublicSuffix::topLevelDomain(const QString& domain)`
- `QString PublicSuffix::registrableDomain(const QString& domain)`
- `QString PublicSuffix::listVersion()`
- `QString PublicSuffix::listCommit()`

`topLevelDomain()` returns the suffix with a leading dot to match the historical
Qt convention. `registrableDomain()` returns the eTLD+1 value, which is often
the most useful form for domain grouping and policy decisions.

## Regenerating Data

Refresh the generated data from the official Public Suffix List:

```bash
python3 generate_public_suffix_data.py .
```

Or generate from an already downloaded file:

```bash
python3 generate_public_suffix_data.py . --psl path/to/public_suffix_list.dat
```

The generator updates:

- `publicsuffix_data.h`
- `publicsuffix_data.cpp`

The input list is converted to ACE/punycode before it is written to C++ source.
This keeps generated files ASCII-only and avoids source encoding issues.

## Integration

Add these files to your Qt project:

- `publicsuffix.h`
- `publicsuffix.cpp`
- `publicsuffix_data.h`
- `publicsuffix_data.cpp`

Link against Qt Core. No Qt private modules are required.

## Notes

The Public Suffix List changes over time. Applications that rely on precise
domain policy decisions should refresh the generated data periodically.

This project intentionally keeps the lookup implementation simple and portable.
It favors readable generated C++ data over Qt's internal compressed hash-table
format.

## License

The code in this repository is distributed under the license in `LICENSE`.

The generated Public Suffix List data is derived from
<https://publicsuffix.org/list/public_suffix_list.dat>, which is distributed
under the Mozilla Public License 2.0. See the Public Suffix List project for
details.
