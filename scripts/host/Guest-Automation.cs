using System;
using System.Collections.Generic;
using System.Reflection;
using System.Runtime.InteropServices;
using ITypeInfo=System.Runtime.InteropServices.ComTypes.ITypeInfo;
using DISPPARAMS=System.Runtime.InteropServices.ComTypes.DISPPARAMS;
using EXCEPINFO=System.Runtime.InteropServices.ComTypes.EXCEPINFO;
using TYPEDESC=System.Runtime.InteropServices.ComTypes.TYPEDESC;
using TYPEATTR=System.Runtime.InteropServices.ComTypes.TYPEATTR;
using FUNCDESC=System.Runtime.InteropServices.ComTypes.FUNCDESC;
using ELEMDESC=System.Runtime.InteropServices.ComTypes.ELEMDESC;
[ComImport,Guid("00020400-0000-0000-C000-000000000046"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface Kod120Dispatch {
    [PreserveSig] int GetTypeInfoCount(out uint count);
    [PreserveSig] int GetTypeInfo(uint index,uint lcid,out ITypeInfo info);
    [PreserveSig] int GetIDsOfNames(ref Guid iid,[MarshalAs(UnmanagedType.LPArray,ArraySubType=UnmanagedType.LPWStr,SizeParamIndex=2)] string[] names,uint count,uint lcid,[Out,MarshalAs(UnmanagedType.LPArray,SizeParamIndex=2)] int[] ids);
    [PreserveSig] int Invoke(int id,ref Guid iid,uint lcid,ushort flags,ref DISPPARAMS parameters,[MarshalAs(UnmanagedType.Struct)] out object result,ref EXCEPINFO exception,out uint badArgument);
}
public static class Kod120GuestAutomation {
    [DllImport("oleaut32.dll")] private static extern int VariantClear(IntPtr value);
    public static object Invoke(object target,string method,object[] arguments) {
        Kod120Dispatch dispatch=(Kod120Dispatch)target;
        Guid iid=Guid.Empty;int[] ids=new int[1];
        int hr=dispatch.GetIDsOfNames(ref iid,new string[]{method},1,0,ids);
        if(hr<0)Marshal.ThrowExceptionForHR(hr);
        int size=IntPtr.Size==8?24:16;
        IntPtr values=Marshal.AllocCoTaskMem(size*arguments.Length);
        int written=0;
        try {
            for(int i=0;i<arguments.Length;i++){
                IntPtr slot=IntPtr.Add(values,i*size);
                for(int j=0;j<size;j++)Marshal.WriteByte(slot,j,0);
                Marshal.GetNativeVariantForObject(arguments[arguments.Length-1-i],slot);written++;
            }
            DISPPARAMS parameters=new DISPPARAMS();parameters.rgvarg=values;parameters.cArgs=arguments.Length;
            EXCEPINFO exception=new EXCEPINFO();object result;uint badArgument;
            hr=dispatch.Invoke(ids[0],ref iid,0,1,ref parameters,out result,ref exception,out badArgument);
            if(hr<0)throw new COMException(method+" failed; reversed argument index="+badArgument+"; "+exception.bstrDescription,hr);
            return result;
        } finally {for(int i=0;i<written;i++)VariantClear(IntPtr.Add(values,i*size));Marshal.FreeCoTaskMem(values);}
    }
    public static object Copy(object session,string source,string destination) {return Invoke(session,"FileCopyToGuest",new object[]{source,destination,new int[0]});}
    public static object CopyFrom(object session,string source,string destination) {return Invoke(session,"FileCopyFromGuest",new object[]{source,destination,new int[0]});}
    public static object Start(object session,string executable,string[] arguments) {return Invoke(session,"ProcessCreate",new object[]{executable,arguments,String.Empty,new string[0],new int[]{1,4},(uint)0});}
    public static object StartProfiled(object session,string executable,string[] arguments) {return Invoke(session,"ProcessCreate",new object[]{executable,arguments,String.Empty,new string[0],new int[]{1,4,8},(uint)0});}
    private static string TypeText(TYPEDESC description) {
        VarEnum type=(VarEnum)description.vt;
        if(type==VarEnum.VT_PTR || type==VarEnum.VT_SAFEARRAY){TYPEDESC inner=(TYPEDESC)Marshal.PtrToStructure(description.lpValue,typeof(TYPEDESC));return type+"("+TypeText(inner)+")";}
        return type.ToString();
    }
    public static string Describe(object target,string method){
        Kod120Dispatch dispatch=(Kod120Dispatch)target;ITypeInfo info;int hr=dispatch.GetTypeInfo(0,0,out info);
        if(hr<0)Marshal.ThrowExceptionForHR(hr);
        IntPtr attribute;info.GetTypeAttr(out attribute);
        try{
            TYPEATTR type=(TYPEATTR)Marshal.PtrToStructure(attribute,typeof(TYPEATTR));
            for(int i=0;i<type.cFuncs;i++){
                IntPtr function;info.GetFuncDesc(i,out function);
                try{
                    FUNCDESC descriptor=(FUNCDESC)Marshal.PtrToStructure(function,typeof(FUNCDESC));
                    string[] names=new string[32];int count;info.GetNames(descriptor.memid,names,names.Length,out count);
                    if(!String.Equals(names[0],method,StringComparison.OrdinalIgnoreCase))continue;
                    List<string> parameters=new List<string>();int elementSize=Marshal.SizeOf(typeof(ELEMDESC));
                    for(int p=0;p<descriptor.cParams;p++){ELEMDESC element=(ELEMDESC)Marshal.PtrToStructure(IntPtr.Add(descriptor.lprgelemdescParam,p*elementSize),typeof(ELEMDESC));parameters.Add((p+1<count?names[p+1]:"arg"+p)+":"+TypeText(element.tdesc));}
                    return names[0]+"("+String.Join(", ",parameters.ToArray())+")";
                }finally{info.ReleaseFuncDesc(function);}
            }
            return method+":not found";
        }finally{info.ReleaseTypeAttr(attribute);}
    }
}