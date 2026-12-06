using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace AssetIntegrityTransfer {
    public static class ResultDecoder {
        private sealed class Base64Writer : IDisposable {
            private readonly Stream output;
            private readonly SHA256 sha = SHA256.Create();
            private readonly char[] buffer = new char[65536];
            private int count;
            private bool padded;
            public long BytesWritten { get; private set; }

            public Base64Writer(Stream output) { this.output = output; }

            public void Append(char value, bool allowWhitespace) {
                if (allowWhitespace && (value == ' ' || value == '\t' || value == '\r' || value == '\n')) return;
                if (padded) throw new InvalidDataException("Data follows Base64 padding.");
                if (!((value >= 'A' && value <= 'Z') || (value >= 'a' && value <= 'z') ||
                      (value >= '0' && value <= '9') || value == '+' || value == '/' || value == '='))
                    throw new InvalidDataException("Invalid Base64 character in returned data.");
                buffer[count++] = value;
                if (count == buffer.Length) FlushBlock();
            }

            private void FlushBlock() {
                if (count == 0) return;
                if (count % 4 != 0) throw new InvalidDataException("Incomplete Base64 block in returned data.");
                byte[] bytes = Convert.FromBase64CharArray(buffer, 0, count);
                padded = buffer[count - 1] == '=';
                sha.TransformBlock(bytes, 0, bytes.Length, bytes, 0);
                output.Write(bytes, 0, bytes.Length);
                BytesWritten += bytes.Length;
                count = 0;
            }

            public string Complete() {
                FlushBlock();
                sha.TransformFinalBlock(new byte[0], 0, 0);
                return BitConverter.ToString(sha.Hash).Replace("-", "");
            }

            public void Dispose() { sha.Dispose(); }
        }

        private static void ReadTranscript(StreamReader reader, Base64Writer writer, string expectedHash,
                                           string runId, string environment) {
            bool header = false, data = false, cleaned = false, done = false;
            string line;
            while ((line = reader.ReadLine()) != null) {
                if (line.StartsWith("MC_ERROR:", StringComparison.Ordinal) ||
                    line.StartsWith("MC_ABORT:", StringComparison.Ordinal) ||
                    line.StartsWith("MC_CLEANUP_FAILED:", StringComparison.Ordinal))
                    throw new InvalidDataException("The receive log reports a collection or cleanup failure.");
                if (line.StartsWith("MC_HASH:", StringComparison.Ordinal)) {
                    if (header || cleaned || done || !String.Equals(line.Substring(8), expectedHash, StringComparison.Ordinal))
                        throw new InvalidDataException("Unexpected or duplicate archive hash in receive log.");
                    header = true;
                } else if (line.StartsWith("MC_PART:", StringComparison.Ordinal)) {
                    if (!header || cleaned || done || line.Length == 8)
                        throw new InvalidDataException("Returned data is outside the archive transfer.");
                    for (int i = 8; i < line.Length; i++) writer.Append(line[i], false);
                    data = true;
                } else if (line.StartsWith("MC_CLEANED:", StringComparison.Ordinal)) {
                    if (!header || !data || cleaned || done ||
                        !String.Equals(line.Substring(11), runId, StringComparison.Ordinal))
                        throw new InvalidDataException("Missing or mismatched Linux cleanup acknowledgement.");
                    cleaned = true;
                } else if (line.StartsWith("MC_DONE:", StringComparison.Ordinal)) {
                    if (!cleaned || done || !String.Equals(line, "MC_DONE: " + environment, StringComparison.Ordinal))
                        throw new InvalidDataException("Missing or mismatched collection completion acknowledgement.");
                    done = true;
                }
            }
            if (!header || !data || !cleaned || !done)
                throw new InvalidDataException("The receive log is incomplete; no archive was published.");
        }

        public static long Restore(string inputPath, string outputPath, string expectedHash,
                                   bool transcript, string runId, string environment) {
            string partial = outputPath + ".partial";
            bool created = false;
            long bytesWritten;
            if (File.Exists(outputPath) || Directory.Exists(outputPath))
                throw new IOException("Result already exists.");
            try {
                using (var reader = new StreamReader(inputPath, Encoding.UTF8, true, 65536))
                using (var output = new FileStream(partial, FileMode.CreateNew, FileAccess.Write,
                                                   FileShare.None, 65536, FileOptions.SequentialScan)) {
                    created = true;
                    using (var writer = new Base64Writer(output)) {
                        if (transcript) {
                            ReadTranscript(reader, writer, expectedHash, runId, environment);
                        } else {
                            // Compatibility with existing plain Base64 archives, without ReadAllText.
                            var chars = new char[65536];
                            int read;
                            while ((read = reader.Read(chars, 0, chars.Length)) != 0)
                                for (int i = 0; i < read; i++) writer.Append(chars[i], true);
                        }
                        string actual = writer.Complete();
                        if (!String.Equals(actual, expectedHash, StringComparison.Ordinal))
                            throw new InvalidDataException("Returned archive checksum mismatch.");
                        bytesWritten = writer.BytesWritten;
                    }
                }
                File.Move(partial, outputPath);
                created = false;
                return bytesWritten;
            } finally {
                if (created) File.Delete(partial);
            }
        }
    }
}
