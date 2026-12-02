using System.Collections.Immutable;
using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;
using System.Text;
using System.Text.Json;

if (args.Length != 3) throw new ArgumentException("Expected configuration, build directory and Dalamud directory.");
using var config = JsonDocument.Parse(File.ReadAllText(args[0]));
var root = config.RootElement;
var id = root.GetProperty("InternalName").GetString()!;
var version = Version.Parse(root.GetProperty("Version").GetString()!);
var provider = new TypeNames();
using var sdk = Open(Path.Combine(args[2], "FFXIVClientStructs.dll"));
var sdkReader = sdk.GetMetadataReader();
using (var plugin = Open(Path.Combine(args[1], id + ".dll")))
{
    var reader = plugin.GetMetadataReader();
    var assembly = reader.GetAssemblyDefinition();
    if (reader.GetString(assembly.Name) != id || assembly.Version != version)
        throw new InvalidDataException("Plugin identity or version does not match.");
    var dalamud = reader.AssemblyReferences.Select(reader.GetAssemblyReference)
        .Single(reference => reader.GetString(reference.Name) == "Dalamud");
    if (dalamud.Version.Major != 15) throw new InvalidDataException("Expected Dalamud API 15.");
}
foreach (var check in root.GetProperty("NativeChecks").EnumerateArray())
{
    using var binary = Open(Path.Combine(args[1], check.GetProperty("Assembly").GetString()!));
    var reader = binary.GetMetadataReader();
    var typeName = check.GetProperty("Type").GetString();
    var typeNamespace = check.GetProperty("Namespace").GetString();
    var type = reader.TypeDefinitions.Select(reader.GetTypeDefinition).Single(t =>
        reader.GetString(t.Name) == typeName && reader.GetString(t.Namespace) == typeNamespace);
    var methodName = check.GetProperty("Method").GetString();
    var method = type.GetMethods().Select(reader.GetMethodDefinition)
        .Single(m => reader.GetString(m.Name) == methodName);
    var actual = method.DecodeSignature(provider, (object?)null);
    var sdkTypeName = check.GetProperty("SdkType").GetString();
    var sdkDelegateName = check.GetProperty("SdkDelegate").GetString();
    var nativeType = sdkReader.TypeDefinitions.Select(sdkReader.GetTypeDefinition).Single(t => {
        if (sdkReader.GetString(t.Name) != sdkDelegateName) return false;
        var parentHandle = t.GetDeclaringType();
        if (parentHandle.IsNil) return false;
        var parent = sdkReader.GetTypeDefinition(parentHandle);
        if (sdkReader.GetString(parent.Name) != "Delegates") return false;
        var ownerHandle = parent.GetDeclaringType();
        return !ownerHandle.IsNil && sdkReader.GetString(sdkReader.GetTypeDefinition(ownerHandle).Name) == sdkTypeName;
    });
    var nativeInvoke = nativeType.GetMethods().Select(sdkReader.GetMethodDefinition)
        .Single(m => sdkReader.GetString(m.Name) == "Invoke");
    var expected = nativeInvoke.DecodeSignature(provider, (object?)null);
    if (actual.ReturnType != expected.ReturnType || !actual.ParameterTypes.SequenceEqual(expected.ParameterTypes))
        throw new InvalidDataException("Hook does not exactly match the SDK delegate: " + typeName + "." + methodName);
    Console.WriteLine("Verified " + typeName + "." + methodName + ": " + actual.ReturnType + "(" + string.Join(", ", actual.ParameterTypes) + ")");
}
foreach (var path in Directory.EnumerateFiles(args[1], "*.dll", SearchOption.TopDirectoryOnly))
{
    var bytes = File.ReadAllBytes(path);
    using var binary = new PEReader(new MemoryStream(bytes));
    if (binary.ReadDebugDirectory().Any(entry => entry.Type != DebugDirectoryEntryType.Reproducible))
        throw new InvalidDataException("Debug metadata must not be distributed.");
    foreach (var encoding in new[] { Encoding.UTF8, Encoding.Unicode })
    {
        var text = encoding.GetString(bytes);
        if (text.Contains("@gmail.com", StringComparison.OrdinalIgnoreCase) ||
            text.Contains(@"C:\Users\", StringComparison.OrdinalIgnoreCase) ||
            text.Contains("/home/runner/work/", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Contact details or local paths found in packaged binary.");
    }
}
Console.WriteLine("Assembly identity, native hook signatures and binary privacy checks passed.");

static PEReader Open(string path) => new(File.OpenRead(path));

sealed class TypeNames : ISignatureTypeProvider<string, object?>
{
    public string GetArrayType(string element, ArrayShape shape) => element + "[]";
    public string GetByReferenceType(string element) => element + "&";
    public string GetFunctionPointerType(MethodSignature<string> signature) => "function*";
    public string GetGenericInstantiation(string type, ImmutableArray<string> arguments) => type + "<" + string.Join(",", arguments) + ">";
    public string GetGenericMethodParameter(object? context, int index) => "!!" + index;
    public string GetGenericTypeParameter(object? context, int index) => "!" + index;
    public string GetModifiedType(string modifier, string type, bool required) => type;
    public string GetPinnedType(string element) => element;
    public string GetPointerType(string element) => element + "*";
    public string GetPrimitiveType(PrimitiveTypeCode code) => "System." + code;
    public string GetSZArrayType(string element) => element + "[]";
    public string GetTypeFromDefinition(MetadataReader reader, TypeDefinitionHandle handle, byte kind) {
        var type = reader.GetTypeDefinition(handle);
        var parent = type.GetDeclaringType();
        return parent.IsNil ? Join(reader.GetString(type.Namespace), reader.GetString(type.Name)) :
            GetTypeFromDefinition(reader, parent, kind) + "+" + reader.GetString(type.Name);
    }
    public string GetTypeFromReference(MetadataReader reader, TypeReferenceHandle handle, byte kind) {
        var type = reader.GetTypeReference(handle);
        return type.ResolutionScope.Kind == HandleKind.TypeReference ?
            GetTypeFromReference(reader, (TypeReferenceHandle)type.ResolutionScope, kind) + "+" + reader.GetString(type.Name) :
            Join(reader.GetString(type.Namespace), reader.GetString(type.Name));
    }
    public string GetTypeFromSpecification(MetadataReader reader, object? context, TypeSpecificationHandle handle, byte kind)
        => reader.GetTypeSpecification(handle).DecodeSignature(this, context);
    private static string Join(string ns, string name) => ns.Length == 0 ? name : ns + "." + name;
}
