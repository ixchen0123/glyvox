// Measured values as Spanish writes them: a decimal comma, and a no-break
// space before the percent sign. The data itself stays in src/data.
const format = new Intl.NumberFormat("es", {
  minimumFractionDigits: 1,
  maximumFractionDigits: 1,
});

/** 8.94 → 8,9 */
export const decimal = (value: number) => format.format(value);

/** 8.94 → 8,9 %; whole numbers in the data keep no decimals. */
export const percent = (value: number) => `${decimal(value)}\u00a0%`;
export const wholePercent = (value: number) => `${value}\u00a0%`;

/** 2.44 GB → 2,44 GB */
export const size = (text: string) => text.replace(/(\d)\.(\d)/g, "$1,$2");
