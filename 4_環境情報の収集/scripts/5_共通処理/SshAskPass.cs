using System;
using System.Text;

internal static class SshAskPass
{
    private static int Main(string[] args)
    {
        if (args.Length != 1 || Environment.GetEnvironmentVariable("SSH_ASKPASS_PROMPT") == "confirm")
            return 1;

        string prompt = args[0].TrimEnd();
        foreach (string slot in new[] { "First", "Second" })
        {
            string key = "ASSET_CHECK_" + slot;
            string login = Environment.GetEnvironmentVariable(key + "_LOGIN");
            if (String.IsNullOrEmpty(login) || prompt != login + "'s password:")
                continue;

            string password = Environment.GetEnvironmentVariable(key + "_PASSWORD");
            if (String.IsNullOrEmpty(password) || password.IndexOfAny(new[] { '\r', '\n', '\0' }) >= 0)
                return 1;

            if (Encoding.UTF8.GetByteCount(password) > 1023)
                return 1;
            byte[] reply = Encoding.UTF8.GetBytes(password);
            try
            {
                using (var output = Console.OpenStandardOutput())
                {
                    output.Write(reply, 0, reply.Length);
                    output.WriteByte(10);
                }
                return 0;
            }
            finally
            {
                Array.Clear(reply, 0, reply.Length);
            }
        }
        return 1;
    }
}
