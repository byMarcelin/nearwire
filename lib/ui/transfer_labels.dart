import '../transfer_files.dart';

String formatBatchSize(FileBatch batch) =>
    '${batch.fileCount} ${batch.fileCount == 1 ? 'file' : 'files'} · ${formatBytes(batch.bytes)}';

String formatBytes(num value) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];

  var amount = value.toDouble();

  var unit = 0;

  while (amount >= 1024 && unit < units.length - 1) {
    amount /= 1024;

    unit++;
  }

  return '${amount.toStringAsFixed(unit == 0 || amount >= 100 ? 0 : 1)} ${units[unit]}';
}
