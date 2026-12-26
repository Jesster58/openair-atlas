# Accessibility

The design target is WCAG 2.2 AA. Automated checks cover only a subset of the criteria. A full conformance review is still outstanding.

## Using the dashboard

- Use Tab to reach Skip to content, navigation, the theme button, and controls. Choose a view with Enter. Dark mode uses the system setting initially. An explicit choice is stored locally.
- In Map, expand Read map values by state to inspect exact values. Choose County and select a county and year to open its record without using a pointer. The coverage cutoff only applies to Map.
- Open the disclosures below the charts for data tables. Comparison lines have distinct point shapes. Blank observations represent missing readings.
- Scrollable tables receive keyboard focus. On the public site, search by county name or two-letter state abbreviation. The data files are also linked directly.

## Release checks

Run `./test` on a loaded installation. For browser testing use a desktop viewport and 320 CSS pixels, both themes, and reduced motion. Wait for Shiny outputs before checking each view. Expand the tables, exercise the filters, and run axe-core with wcag2a, wcag2aa, wcag21a, wcag21aa and wcag22aa tags. Check the public explorer separately, including searches with no matches.

Before claiming conformance, manually verify focus order and visibility, zoom, text spacing, chart alternatives, and announcements during updates with screen readers on desktop and mobile. Include map controls, downloads, error states and keyboard-only operation.

[Report an accessibility issue](https://github.com/Jesster58/openair-atlas/issues) with the view, browser, and steps to reproduce. Omit personal details and private URLs.
