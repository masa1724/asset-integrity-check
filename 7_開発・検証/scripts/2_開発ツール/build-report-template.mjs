import fs from 'node:fs/promises';
import path from 'node:path';
import { Workbook, SpreadsheetFile, FileBlob } from '@oai/artifact-tool';

const root = process.cwd();
const mode = process.argv[2];
if (['--verify', '--verify-archives'].includes(mode)) {
  const book = await SpreadsheetFile.importXlsx(await FileBlob.load(path.resolve(process.argv[3])));
  const result = book.worksheets.getItem('比較結果');
  const inputs = book.worksheets.getItem('比較に使ったデータ');
  if (book.worksheets.getItemAt(0).name !== result.name || book.worksheets.getItemAt(1).name !== inputs.name) {
    throw new Error('The two report sheets are out of order.');
  }
  const [groups, headers] = result.getRange('A6:GE7').values;
  const fullHashStart = groups.indexOf('SHA-256（全64桁）');
  const environmentCount = (fullHashStart - 4) / 2;
  if (!Number.isInteger(environmentCount) || environmentCount < 1 || headers.slice(0, 4).join('/') !== '区分/資材名/判定/比較状況' ||
      !headers.slice(4, fullHashStart).every((value, index) => value === (index % 2 ? '資材日時' : 'ハッシュ・状態'))) {
    throw new Error('Unexpected comparison headers.');
  }
  const fullHashHeaders = headers.slice(fullHashStart).filter(Boolean);
  const environments = groups.slice(4, fullHashStart).filter(Boolean);
  if (fullHashHeaders.length !== environmentCount || environments.length !== environmentCount ||
      !fullHashHeaders.every((name, index) => name === environments[index])) {
    throw new Error('Full hash headers do not match the report environments.');
  }
  if (mode === '--verify-archives' && !result.getRange('B8:B150').values.some((row) => String(row[0]).includes('!/'))) {
    throw new Error('No archive entry found in the report.');
  }
  const output = path.join(root, '7_開発・検証/outputs', process.argv[4] || 'report-preview');
  await fs.mkdir(output, { recursive: true });
  for (const [sheet, file] of [[result, 'comparison'], [inputs, 'inputs']]) {
    const region = sheet.getUsedRange().address.split('!').at(-1);
    const preview = await book.render({ sheetName: sheet.name, range: region, scale: 1, format: 'png' });
    await fs.writeFile(path.join(output, file + '.png'), new Uint8Array(await preview.arrayBuffer()));
  }
  process.exit(0);
}

const book = Workbook.create();
const result = book.worksheets.add('比較結果');
book.worksheets.add('比較に使ったデータ');

// The writer reads these styles by position and replaces both worksheet grids.
const styles = [
  { label: 'Title', font: { size: 14, bold: true, color: '#233B50' } },
  { label: 'Muted', font: { color: '#536471' } },
  { label: 'Group', fill: '#EAF1F5', horizontalAlignment: 'center', font: { bold: true, color: '#233B50' } },
  { label: 'Header', fill: '#F2F2F2', horizontalAlignment: 'center', font: { bold: true, color: '#233B50' } },
  { label: 'Text' },
  { label: 'Match', fill: '#E8F4EC', horizontalAlignment: 'center', font: { color: '#205732', bold: true } },
  { label: 'Mismatch', fill: '#FCEBED', horizontalAlignment: 'center', font: { color: '#8C2337', bold: true } },
  { label: 'Unavailable', fill: '#FFF2D9', horizontalAlignment: 'center', font: { color: '#774605', bold: true } },
  { label: 'Date', horizontalAlignment: 'center', numberFormat: 'yyyy/mm/dd hh:mm:ss' },
  { label: 'Link', fill: '#FCEBED', font: { color: '#184D75', underline: 'single' } },
  { label: 'Excluded', fill: '#F1F3F5', font: { color: '#536471' } },
  { label: 'Section', fill: '#EAF1F5', font: { bold: true, color: '#233B50' } },
];
for (const [index, style] of styles.entries()) {
  const cell = result.getCell(0, index);
  const { label, font, numberFormat, ...format } = style;
  cell.values = [[label]];
  cell.format = {
    verticalAlignment: 'center', wrapText: true,
    font: { name: 'Yu Gothic UI', size: 10, color: '#1E2934', ...font },
    ...format,
  };
  if (numberFormat) cell.setNumberFormat(numberFormat);
}
book.recalculate();
const target = path.join(root, '5_比較レポート作成/scripts/2_Excelひな形/ReportTemplate.xlsx');
await (await SpreadsheetFile.exportXlsx(book)).save(target);
