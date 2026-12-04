// Обработка архивов, созданных FreeArc:
//   чтение и декодирование Footer блока и блоков оглавления
#include <stdlib.h>
#include <stdio.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <string.h>

#include "../Environment.h"
#include "../Compression/Compression.h"
#include "../Compression/MultiThreading.cpp"    // required for inclusion of multi-threading primitives used by multi-method Decompress() and DecompressMem()
#include "../Compression/_Encryption/C_Encryption.h"
#ifdef __cplusplus
#include <new>                             // std::nothrow
#endif

#define FREEARC_FILE_EXTENSION             "arc"
#define aSIGNATURE make4byte(65,114,67,1)  /* Сигнатура архивов FreeArc: ArC */
#define MAX_FOOTER_DESCRIPTOR_SIZE 4096    /* Максимальный размер дескриптора блока архива */
#define MAX_CONTROL_BLOCK_SIZE     (1<<30) /* Upper limit for the packed and unpacked size of a control block (footer/directory block).
                                              Protects against integer overflows and absurd memory allocations caused by damaged or malicious archives.
                                              Must stay well below INT_MAX since DecompressMem() takes int sizes */

/******************************************************************************
** Класс, реализующий массивы, знающие свой размер :) *************************
******************************************************************************/
#ifdef __cplusplus
template <typename T> class ARRAY
{
public:
  int size;                         // Кол-во элементов в массиве
  T  *data;                         // Данные, хранящиеся в массиве
  bool autodelete;                  // Автоматически удалять data при удалении самого массива

  void setsize (int _size)          {size = 0;  data = NULL;  autodelete = TRUE;   // keep the object consistent even if a CHECK below longjmp()s away
                                     CHECK (FREEARC_ERRCODE_BAD_HEADERS,  _size>=0,  (s,"ERROR: archive structure corrupted (bad number of elements)"));
                                     if (_size>0)  data = new (std::nothrow) T[_size];
                                     CHECK (FREEARC_ERRCODE_NOT_ENOUGH_MEMORY,  data || _size<=0,  (s,"ERROR: can't alloc memory for %d array elements", _size));
                                     if (data)  size = _size;}  // CHECK returns to the caller in unarc.dll, so size should never exceed the allocated space
  void resize (int _size)           {if(autodelete) delete[] data; setsize(_size);}            // Изменить длину уже существующего массива
  void set (int _size, void* ptr)   {resize(0); size=_size, data=(T*)ptr, autodelete=FALSE;}   // Использовать в качестве содержимого массива указанный кусок в памяти
  ARRAY (int _size=0)               {setsize (_size);}                                         // Создать массив с длиной _size
  ~ARRAY()                          {resize(0);}
  T& operator[] (int i)             {return data[i];}
  T& operator() (int i)             {return data[i];}
};

#endif  // __cplusplus


/******************************************************************************
** Синонимы для простых типов, используемых в программе ***********************
******************************************************************************/
typedef time_t   XFILETIME;        // дата/время файла
typedef int      BOOL;             // булевский тип
typedef uint32   CRC;              // CRC файла
typedef char*    COMPRESSOR;       // метод сжатия
typedef int      BLOCKTYPE;        // тип архивного блока:
enum {DESCR_BLOCK=0, HEADER_BLOCK, DATA_BLOCK, DIR_BLOCK, FOOTER_BLOCK, RECOVERY_BLOCK};

struct BLOCK                       // информация о блоке архива
{
  BLOCKTYPE  type;
  COMPRESSOR compressor;
  FILESIZE   pos;
  FILESIZE   origsize;
  FILESIZE   compsize;
  CRC        crc;
};

struct BLOCK_DESCRIPTOR : BLOCK {};// дескриптор блока архива

typedef char* GenerateDecryptionCallback (char*, char*, void*);


/******************************************************************************
** Чтение потока данных *******************************************************
******************************************************************************/
class MEMORY_BUFFER
{
public:
    char *buf;         // адрес начала буфера, необходим для освобождения памяти
    char *bufend;      // адрес после буфера, используется для проверки выхода за его пределы
    char *p;           // текущий указатель чтения

    MEMORY_BUFFER () {buf = p = bufend = NULL;}
    ~MEMORY_BUFFER() {free (buf);}

    // Использовать буфер для чтения данных из файла `file` с позиции `pos` длины `len`
    MEMORY_BUFFER& open (MYFILE &file, FILESIZE pos, FILESIZE size)
    {
      free (buf);  buf = p = bufend = NULL;   // Освободим предыдущий использованный буфер (and forget it, so a failed CHECK can't lead to double free)
      // The block must lie completely inside the archive file (FILESIZE is signed, so negative values have to be rejected explicitly)
      FILESIZE filesize = file.size();
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  pos>=0 && size>=0 && size<=MAX_CONTROL_BLOCK_SIZE && filesize>=0 && pos<=filesize && size<=filesize-pos,
                                           (s,"ERROR: archive structure corrupted (control block lies outside of archive)"));
      buf = (char*) malloc (size_t(size)+8);   // Мы выделяем 8 лишних байт, чтобы можно было быстро декодировать целые числа, не опасаясь выйти за границу буфера
      CHECK (FREEARC_ERRCODE_NOT_ENOUGH_MEMORY,  buf,  (s,"ERROR: can't alloc %lu memory bytes", (unsigned long)(size+8)));
      memset (buf+size, 0, 8);                 // readInteger() & co. may look up to 8 bytes past the current position
      p = bufend = buf;
      file.seek (pos);
      file.read (buf, size);
      p=buf, bufend=p+size;
      return *this;
    }

    // Прочитать данные из файла в буфер, распаковать их и проверить их CRC
    MEMORY_BUFFER& openCompressedCheckCRC (COMPRESSOR compressor, FILESIZE origsize, MYFILE &file, FILESIZE pos, FILESIZE compsize, CRC right_crc)
    {
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  strlen(compressor) < MAX_COMPRESSOR_STRLEN,  (s,"ERROR: archive structure corrupted (compression method too long)"));
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  origsize>=0 && origsize<=MAX_CONTROL_BLOCK_SIZE,  (s,"ERROR: archive structure corrupted (bad control block size)"));
      open (file, pos, compsize);
      char *origbuf = (char*) malloc (size_t(origsize)+8);  // Лишние 8 байт для запаса при выполнении readInteger
      CHECK (FREEARC_ERRCODE_NOT_ENOUGH_MEMORY,  origbuf,  (s,"ERROR: can't alloc %lu memory bytes", (unsigned long)(origsize+8)));
      memset (origbuf+origsize, 0, 8);   // readInteger() & co. may look up to 8 bytes past the current position
      int result = DecompressMem (compressor, buf, int(compsize), origbuf, int(origsize));
      free(buf), p=buf=origbuf, bufend=buf+origsize;   // origbuf is owned by this object from now on, so it is freed even if a CHECK below fails
      CHECK (result,  result!=FREEARC_ERRCODE_INVALID_COMPRESSOR,  (s,"ERROR: unsupported compression method \"%s\"", compressor));
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  result==int(origsize),  (s,"ERROR: archive structure corrupted (decompression of control block failed)"));
      CRC crc = CalcCRC (buf, origsize);
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  crc==right_crc,  (s,"ERROR: archive structure corrupted (control block failed CRC check)"))
      return *this;
    }

    // Прочитать данные из файла в буфер и проверить соответствие их CRC значению, записанному в последних байтах этих данных
    MEMORY_BUFFER& openWithCRCAtEnd (MYFILE &file, FILESIZE pos, FILESIZE size)
    {
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  size >= FILESIZE(sizeof(CRC)),  (s,"ERROR: archive structure corrupted (descriptor too short)"));
      open (file, pos, size);
      bufend -= sizeof(CRC);
      CRC right_crc;  memcpy (&right_crc, bufend, sizeof(CRC));
      CRC crc = CalcCRC (buf, bufend-buf);
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  crc==right_crc,  (s,"ERROR: archive structure corrupted (descriptor failed CRC check)"))
      return *this;
    }


    // Достигнут конец буфера?
    bool eof ()         {return p>=bufend;}
    // Продвинуть указатель чтения на n байтов вперёд и проверить, что мы не вышли за конец буфера :)
    // (the check is done BEFORE moving the pointer, so the invariant buf<=p<=bufend always holds)
    void skip (int n)   {CHECK(FREEARC_ERRCODE_BAD_HEADERS,  n>=0 && n<=bufend-p,  (s,"ERROR: archive structure corrupted (bad data)"));  p+=n;}
    // Number of bytes left in the buffer
    FILESIZE left ()    {return bufend-p;}
    // Check that `n` elements, each occupying at least `minsize` bytes, may be present in the rest of buffer (protects array allocations against bogus counters)
    void check_count (int n, int minsize)  {CHECK(FREEARC_ERRCODE_BAD_HEADERS,  n>=0 && n <= left()/minsize,  (s,"ERROR: archive structure corrupted (bad number of elements)"));}

    // Unaligned loads (the 8 zero bytes after bufend make it safe to load up to 8 bytes starting at any p<=bufend)
    static uint16 load16 (const char *ptr)  {uint16 x;  memcpy (&x, ptr, sizeof(x));  return x;}
    static uint32 load32 (const char *ptr)  {uint32 x;  memcpy (&x, ptr, sizeof(x));  return x;}
    static uint64 load64 (const char *ptr)  {uint64 x;  memcpy (&x, ptr, sizeof(x));  return x;}

    // Прочитать целое число в формате с переменной длиной
    uint64 readInteger()
    {
      uint32 x = load32(p);
           if ((x&  1)==  0)  {skip(1); return (x & ((1u<< 8)-1))>>1;}
      else if ((x&  3)==  1)  {skip(2); return (x & ((1u<<16)-1))>>2;}
      else if ((x&  7)==  3)  {skip(3); return (x & ((1u<<24)-1))>>3;}
      else if ((x& 15)==  7)  {skip(4); return (x               )>>4;}
      uint64 y = load64(p);
           if ((x& 31)== 15)  {skip(5); return (y & ((uint64(1)<<40)-1))>>5;}
      else if ((x& 63)== 31)  {skip(6); return (y & ((uint64(1)<<48)-1))>>6;}
      else if ((x&127)== 63)  {skip(7); return (y & ((uint64(1)<<56)-1))>>7;}
      else if ((x&255)==127)  {skip(8); return (y                      )>>8;}
      else                    {skip(1); uint64 y = load64(p); skip(8); return y;}
    }

    template <typename T> MEMORY_BUFFER &read (T *x)   {*x = readInteger();                       return *this;}
    template <typename T> MEMORY_BUFFER &read1(T *x)   {*x = *(uint8 *)p & ((1u<< 8)-1); skip(1); return *this;}
    template <typename T> MEMORY_BUFFER &read2(T *x)   {*x = load16(p)   & ((1u<<16)-1); skip(2); return *this;}
    template <typename T> MEMORY_BUFFER &read4(T *x)   {*x = load32(p)                 ; skip(4); return *this;}

    // Minimal number of bytes occupied in the buffer by one element of given type
    static int min_encoded_size (void*)              {return 1;}     // integers in variable-length format, chars, strings
    static int min_encoded_size (BLOCK_DESCRIPTOR*)  {return 9;}     // type, compressor, pos, origsize, compsize (1+ byte each) and 4-byte crc

    // Прочитать `n` значений и создать из них структурированный массив
    template <typename T> MEMORY_BUFFER &read (int n, ARRAY<T> *array)
    {
      check_count (n, min_encoded_size ((T*)NULL));
      array->resize(n);
      iterate (n, read( &((*array)[i]) ));
      return *this;
    }
    // Аналогично предыдущему, но читаются однобайтовые значения
    template <typename T> MEMORY_BUFFER &read1 (int n, ARRAY<T> *array)
    {
      check_count (n, 1);
      array->resize(n);
      iterate (n, read1( &((*array)[i]) ));
      return *this;
    }
    // Аналогично предыдущему, но читаются четырёхбайтовые значения
    template <typename T> MEMORY_BUFFER &read4 (int n, ARRAY<T> *array)
    {
      check_count (n, 4);
      array->resize(n);
      iterate (n, read4( &((*array)[i]) ));
      return *this;
    }

    // Прочитать из буфера кол-во элементов в массиве и затем его содержимое
    template <typename T> MEMORY_BUFFER &read( ARRAY<T> *array)
    {
      int n; read (&n);        // прочитать количество элементов в массиве
      return read (n, array);  // перейти к чтению элементов массива
    }

    MEMORY_BUFFER &read (char *x)     // Прочитать символ
    {
      *x = *(char*)p;
      skip(1);
      return *this;
    }

    MEMORY_BUFFER &read (char* *x)    // Прочитать строку
    {
      char *end = (char*) memchr( p, '\0', (uint8*)bufend - (uint8*)p);
      CHECK(FREEARC_ERRCODE_BAD_HEADERS,  end,  (s,"ERROR: archive structure corrupted (bad string)"));
      *x = (char*)p;         // Прочитанная строка будет указывать непосредственно в буфер
      p = end+1;
      return *this;
    }

    MEMORY_BUFFER &read (BLOCK_DESCRIPTOR *x)    // Прочитать дескриптор блока архива
    {
      read (&x->type);
      read (&x->compressor);
      read (&x->pos);
      read (&x->origsize);
      read (&x->compsize);
      read4(&x->crc);
      return *this;
    }
};


/******************************************************************************
** Strings read from the archive **********************************************
******************************************************************************/

// Length of the well-formed (shortest form) UTF-8 sequence starting at s, or 0 if the sequence is invalid, overlong or truncated.
// Never looks past the terminating NUL
static inline int unarc_utf8_seqlen (const unsigned char *s)
{
  int n;  unsigned char lo = 0x80, hi = 0xBF;           // allowed range for the second byte of the sequence
  if      (s[0] < 0x80)  return 1;
  else if (s[0] < 0xC2)  return 0;                      // continuation byte or overlong 2-byte sequence
  else if (s[0] < 0xE0)  n = 2;
  else if (s[0] < 0xF0)  {n = 3;  if (s[0]==0xE0)  lo = 0xA0;}
  else if (s[0] < 0xF5)  {n = 4;  if (s[0]==0xF0)  lo = 0x90;  if (s[0]==0xF4)  hi = 0x8F;}
  else                   return 0;
  if (s[1] < lo  ||  s[1] > hi)  return 0;
  for (int i=2; i<n; i++)
    if (s[i] < 0x80  ||  s[i] > 0xBF)  return 0;
  return n;
}

// Neutralize chars of a string read from the archive that are dangerous to print or to convert (modifies the string in place, never changes its length):
// - control chars (C0 except for \t\n\r when keep_newlines, DEL, and C1 chars encoded in UTF-8) may be interpreted by a terminal as escape sequences;
// - on Windows also invalid UTF-8 sequences: utf8_to_utf16() decodes f.e. overlong "\xC0\xAF" into '/', and reads past the end of string after a truncated sequence.
//   Unix filenames are just byte strings, so invalid UTF-8 is left alone there
static inline char *unarc_sanitize_chars (char *str, bool keep_newlines = FALSE)
{
  for (unsigned char *s = (unsigned char*) str;  *s; )
  {
    int n = unarc_utf8_seqlen (s);
    if (n==1) {
      if ((*s < 0x20 || *s == 0x7F)  &&  !(keep_newlines && (*s=='\t' || *s=='\n' || *s=='\r')))
        *s = '_';
    } else if (n==2) {
      if (s[0]==0xC2 && s[1] < 0xA0)  s[0] = s[1] = '_';  // U+0080..U+009F
    } else if (n==0) {
#ifdef FREEARC_WIN
      *s = '_';
#endif
      n = 1;
    }
    s += n;
  }
  return str;
}


/*****************************************************************************************************
** Локальный дескриптор блока архива, т.е. находящийся в архиве непосредственно после самого блока ***
*****************************************************************************************************/

struct LOCAL_BLOCK_DESCRIPTOR : BLOCK
{
  MEMORY_BUFFER buffer;  // Буфер, используемый для чтения дескриптора. Прочитанное значение compressor будет указывать на строку в этом буфере

  // Прочитать из архива локальный дескриптор блока
  LOCAL_BLOCK_DESCRIPTOR (MYFILE &arcfile, FILESIZE descr_pos)
  {
    FILESIZE arcsize = arcfile.size();
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  descr_pos>=0 && descr_pos<arcsize,  (s,"ERROR: archive structure corrupted (strange descriptor)"));
    FILESIZE descr_size  =  mymin (arcsize-descr_pos, MAX_FOOTER_DESCRIPTOR_SIZE);
    buffer.openWithCRCAtEnd (arcfile, descr_pos, descr_size);
    uint32 sign;
    buffer.read4 (&sign );
    buffer.read  (&type );
    buffer.read  (&compressor );
    buffer.read  (&origsize );
    buffer.read  (&compsize );
    buffer.read4 (&crc );
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  sign==aSIGNATURE && origsize>0 && origsize<=MAX_CONTROL_BLOCK_SIZE && compsize>0 && compsize<=descr_pos && compsize<=MAX_CONTROL_BLOCK_SIZE
                                         && strlen(compressor) < MAX_COMPRESSOR_STRLEN,  (s,"ERROR: archive structure corrupted (strange descriptor)"));
    unarc_sanitize_chars (compressor);   // it may be printed in error messages
    pos = descr_pos-compsize;
    //printf("%4.4s %d %s %u %u %08x\n", &sign, type, compressor, origsize, compsize, crc);
  }
};

// Локальный дескриптор FOOTER BLOCK
struct FOOTER_BLOCK_LOCAL_DESCRIPTOR : LOCAL_BLOCK_DESCRIPTOR
{
  // Прочитать локальный дескриптор блока и выполнить дополнительные проверки, имеющие смысл только для FOOTER BLOCK
  FOOTER_BLOCK_LOCAL_DESCRIPTOR (MYFILE &arcfile, FILESIZE descr_pos)  :  LOCAL_BLOCK_DESCRIPTOR (arcfile, descr_pos)
  {
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  type==FOOTER_BLOCK,  (s,"ERROR: archive structure corrupted (footer block not found)"));
  }
};

// Найти в архивном файле дескриптор FOOTER BLOCK и возвратить его позицию
FILESIZE FindFooterDescriptor (MYFILE &arcfile)
{
  char buf[MAX_FOOTER_DESCRIPTOR_SIZE];
  FILESIZE arcsize = arcfile.size();
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  arcsize >= FILESIZE(sizeof(uint32)),  (s,"ERROR: this is not FreeArc archive or this archive is corrupt"));   // also catches size()==-1 (non-seekable file)
  FILESIZE size = mymin (arcsize, MAX_FOOTER_DESCRIPTOR_SIZE);  // мы будем искать сигнатуру в последних size байтах архива
  arcfile.seek (arcsize-size);
  arcfile.read (buf, size);
  for (char *ptr=buf+size-sizeof(uint32); ; ptr--) {
    uint32 sign;  memcpy (&sign, ptr, sizeof(sign));
    if (sign == aSIGNATURE)    return (arcsize-size)+(ptr-buf);   // Позиция в файле сигнатуры, с которой начинается дескриптор FOOTER BLOCK
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  ptr>buf,  (s,"ERROR: this is not FreeArc archive or this archive is corrupt"));   // Сигнатура не найдена в последних MAX_FOOTER_DESCRIPTOR_SIZE байтах архива
  }
}


/******************************************************************************
** Информация о структуре архива (т.е. всех служебных блоках) *****************
******************************************************************************/
class ARCHIVE
{
private:
  MEMORY_BUFFER buffer;  // Буфер, хранящий содержимое FOOTER BLOCK. Уничтожается только при закрытии архива, поскольку мы используем ссылки на хранящиеся в нём данные
public:
  MYFILE arcfile;        // Файл архива. Открывается при создании ARCHIVE и закрывается при его уничтожении
  ARRAY <BLOCK_DESCRIPTOR> control_blocks_descriptors;   // Дескрипторы служебных блоков архива, читаемые из FOOTER BLOCK
  int                      arcLocked;  // Признак того, что архив закрыт от изменений
  ARRAY <char>             arcComment; // Комментарий к архиву. Может содержать нулевые символы
  FILESIZE                 SFXSize;    // Размер SFX-модуля перед архивом

  ARCHIVE () {}
  ARCHIVE (FILENAME arcname) : arcfile (arcname, READ_MODE) {}                          // Открывает файл архива
  void read_structure (GenerateDecryptionCallback* GenerateDecryption, void *auxdata);  // Считывает описания служебных блоков
};

// Считывает из FOOTER BLOCK описания служебных блоков
void ARCHIVE::read_structure (GenerateDecryptionCallback* GenerateDecryption, void *auxdata)
{
  FILESIZE pos = FindFooterDescriptor (arcfile);            // Найти в архиве дескриптор FOOTER BLOCK
  FOOTER_BLOCK_LOCAL_DESCRIPTOR arcFooter (arcfile, pos);   // Прочитать этот дескриптор и расшифровать его

  // Добавить в алгоритм распаковки ключи для дешифрования
  char compressor_buf[MAX_COMPRESSOR_STRLEN];
  char *compressor = GenerateDecryption? GenerateDecryption (arcFooter.compressor, compressor_buf, auxdata) : arcFooter.compressor;

  buffer.openCompressedCheckCRC (compressor, arcFooter.origsize, arcfile, arcFooter.pos, arcFooter.compsize, arcFooter.crc); // Прочитать в буфер содержимое FOOTER BLOCK
  buffer.read (&control_blocks_descriptors);                // Декодировать из буфера дескрипторы служебных блоков архива
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  control_blocks_descriptors.size > 0,  (s,"ERROR: archive structure corrupted (no control blocks)"));
  FILESIZE arcsize = arcfile.size();
  iterate_array (i, control_blocks_descriptors) {
    // Заменим относительные адреса блоков (хранящиеся как смещение относительно начала ЭТОГО блока) на абсолютные.
    // The range check keeps the subtraction free of overflows and the resulting position inside of the archive file
    // (sizes/positions of the blocks that are really read are checked again by MEMORY_BUFFER::open)
    FILESIZE relpos = control_blocks_descriptors[i].pos;
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  relpos <= arcFooter.pos && relpos >= arcFooter.pos-arcsize,  (s,"ERROR: archive structure corrupted (bad control block position)"));
    control_blocks_descriptors[i].pos  =  arcFooter.pos - relpos;
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  strlen(control_blocks_descriptors[i].compressor) < MAX_COMPRESSOR_STRLEN,  (s,"ERROR: archive structure corrupted (compression method too long)"));
    unarc_sanitize_chars (control_blocks_descriptors[i].compressor);   // it may be printed in error messages
    //printf("%d %d\n", control_blocks_descriptors[i].pos, control_blocks_descriptors[i].compsize);
  }
  SFXSize = control_blocks_descriptors[0].pos;   // всё, что находится перед первым блоком архива, можно смело считать SFX-модулем :)
  buffer.read1 (&arcLocked);                     // 1 байт: 1 - архив заблокирован от дальнейших изменений, 0 - нет
  int cmtlen;  buffer.read (&cmtlen);            // Комментарий старого образца - в UCS4
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  cmtlen>=0 && cmtlen <= buffer.left()/4,  (s,"ERROR: archive structure corrupted (bad comment)"));
  arcComment.set (cmtlen, buffer.p);
  for (int i=0; i<cmtlen; i++)  arcComment[i] = buffer.p[i*4];
  buffer.skip (cmtlen*4);
  char *rr_settings; if (!buffer.eof())  buffer.read (&rr_settings);
  if (!buffer.eof()) {
    buffer.read (&cmtlen);                       // Комментарий кодируется как массив символов с явно заданной длиной
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  cmtlen>=0 && cmtlen <= buffer.left(),  (s,"ERROR: archive structure corrupted (bad comment)"));
    if (cmtlen>0)  arcComment.set (cmtlen, buffer.p);
  }
  //printf("%d %d %*.*s\n", arcLocked, arcComment.size, arcComment.size, arcComment.size, &arcComment[0]);
}


/******************************************************************************
** Безопасность имён файлов *****************************************************
******************************************************************************/

#ifdef FREEARC_WIN
// Is the path component [p,q) a reserved DOS device name (CON, PRN, AUX, NUL, COM1..COM9, LPT1..LPT9), possibly followed by an extension?
static inline bool unarc_is_device_name (const char *p, const char *q)
{
  size_t len = 0;  while (p+len < q  &&  p[len]!='.'  &&  p[len]!=' ')  len++;   // Windows ignores the extension and trailing spaces
  if (len<3 || len>4)  return FALSE;
  char base[5] = {0};
  for (size_t i=0; i<len; i++)  base[i] = toupper ((unsigned char) p[i]);
  if (len==3)  return strequ(base,"CON") || strequ(base,"PRN") || strequ(base,"AUX") || strequ(base,"NUL");
  return (strncmp(base,"COM",3)==0 || strncmp(base,"LPT",3)==0)  &&  base[3]>='1' && base[3]<='9';
}
#endif

// Make a filename read from the archive safe for extraction (modifies the string in place, never makes it longer):
// neutralize control chars (and invalid UTF-8 on Windows), replace alternative path delimiters by the native one
// and remove "." and ".." path components (sanitize_filename), on Windows also neutralize drive letters/alternate data streams (':'),
// path components made only of dots and spaces and DOS device names, and finally strip leading path delimiters,
// so that the result is always a path RELATIVE to the destination directory
static inline char *unarc_sanitize_path (char *name)
{
  unarc_sanitize_chars (name);
  sanitize_filename (name);
#ifdef FREEARC_WIN
  for (char *p=name; *p; p++)
    if (*p==':')  *p = '_';
  for (char *p=name; *p; )                 // p points to the start of a path component
  {
    char *q=p;  bool dots_and_spaces_only = TRUE;
    for ( ; *q && !is_path_char(*q); q++)
      if (*q!='.' && *q!=' ')  dots_and_spaces_only = FALSE;
    if (dots_and_spaces_only)              // "...", ". .", ".. " and the like may be treated by Windows as "." or ".."
      for (char *r=p; r<q; r++)  *r = '_';
    else if (unarc_is_device_name (p, q))  // "CON", "nul.txt", "COM1" and the like refer to devices rather than files
      *p = '_';
    p = *q? q+1 : q;
  }
#endif
  char *p = name;
  while (*p && is_path_char(*p))  p++;     // Strip leading path delimiters, i.e. make absolute paths relative
  if (p != name)  memmove (name, p, strlen(p)+1);
  return name;
}

// Check that the relative filename `name` can't escape from the destination directory
static inline bool unarc_is_safe_path (const char *name)
{
  if (*name && is_path_char(*name))        // absolute path, UNC path or path relative to the root of current drive
    return FALSE;
#ifdef FREEARC_WIN
  if (strchr (name, ':'))                  // drive letter or alternate data stream
    return FALSE;
#endif
  for (const char *p=name; *p; )           // p points to the start of a path component
  {
    const char *q=p;
    while (*q && !is_path_char(*q))  q++;
    if (q-p==2 && p[0]=='.' && p[1]=='.')  // ".." component
      return FALSE;
#ifdef FREEARC_WIN
    const char *r=p;  while (r<q && (*r=='.' || *r==' '))  r++;
    if (q>p && r==q)                       // component made only of dots and spaces
      return FALSE;
#endif
    p = *q? q+1 : q;
  }
  return TRUE;
}


/******************************************************************************
** Блок каталога **************************************************************
******************************************************************************/
class DIRECTORY_BLOCK
{
public:
  MYFILE &arcfile;                     // Файл архива, которому принадлежит сей славный блок каталога
private:
  MEMORY_BUFFER buffer;                // Буфер, хранящий весь каталог в бинарном виде. Раскодированные имена файлов ссылаются на этот буфер, поэтому он не удаляется до завершения работы с каталогом

  int               dirs_in_block;     // Количество каталогов, записанных в этом DIRECTORY BLOCK
  ARRAY <FILENAME>  dirs;              // Имена каталогов
  ARRAY <int>       dir_numbers;       // Номер каталога для каждого из файлов
public:
  FILENAME  dirname (int i)  {return dirs[dir_numbers[i]];}  // Имя каталога для i-го файла
  FILENAME  fullname(int i, char buffer[]);                  // Полное имя i-го файла
  int               total_files;       // Количество файлов, описанных в этом блоке каталога
  ARRAY <FILENAME>  name;              // Имена файлов (без имени каталога)
  ARRAY <FILESIZE>  size;              // Размеры файлов
  ARRAY <XFILETIME> time;              // Время модификации файлов
  ARRAY <BOOL>      isdir;             // Булевские флаги "это каталог?"
  ARRAY <CRC>       crc;               // CRC файлов

  int                       num_of_blocks;  // Кол-во блоков данных
  ARRAY <int>               num_of_files;   // Кол-во файлов в каждом блоке данных, которое после чтения заголовка заменяется на номер первого файла В СЛЕДУЮЩЕМ блоке для block_start()/block_end()
  ARRAY <BLOCK_DESCRIPTOR>  data_block;     // Описания блоков данных (компрессор, позиция в архиве, длина)

  int block_start (int block_num)  {return block_num>0? num_of_files[block_num-1] : 0;}  // Номер первого файла в блоке данных block_num
  int block_end   (int block_num)  {return num_of_files[block_num];}                     // Номер первого файла в следующем блоке данных (т.е. последнего в этом + 1)

  // Читает из архива содержимое блока каталога и декодирует его так, чтобы обеспечить быстрый доступ к описанию любого файла и любого блока данных
  DIRECTORY_BLOCK (ARCHIVE &arc, BLOCK &block_info, GenerateDecryptionCallback* GenerateDecryption, void *auxdata);
};

DIRECTORY_BLOCK::DIRECTORY_BLOCK (ARCHIVE &arc, BLOCK &block_info, GenerateDecryptionCallback* GenerateDecryption, void *auxdata) : arcfile (arc.arcfile)
{
  // Добавить в алгоритм распаковки ключи для дешифрования
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  block_info.type == DIR_BLOCK,  (s,"INTERNAL ERROR: must be dir block"));
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  strlen(block_info.compressor) < MAX_COMPRESSOR_STRLEN,  (s,"ERROR: archive structure corrupted (compression method too long)"));
  char compressor_buf[MAX_COMPRESSOR_STRLEN];
  char *compressor = GenerateDecryption? GenerateDecryption (block_info.compressor, compressor_buf, auxdata) : block_info.compressor;

  // Прочитам в буфер содержимое каталога, распакуем его и проверим CRC
  buffer.openCompressedCheckCRC (compressor, block_info.origsize, arcfile, block_info.pos, block_info.compsize, block_info.crc);

  // Прочитать общее кол-во solid-блоков и информацию о каждом из них - кол-во файлов, компрессор,
  // смещение начала solid-блока относительно блока каталога, и упакованный размер
  // (each read(n,array) checks that n is non-negative and that n elements may fit into the rest of buffer)
  buffer.read  (&num_of_blocks);    buffer.read  (num_of_blocks, &num_of_files);
  ARRAY <COMPRESSOR> compressors;   buffer.read  (num_of_blocks, &compressors);
  ARRAY <FILESIZE>   offsets;       buffer.read  (num_of_blocks, &offsets);
  ARRAY <FILESIZE>   compsizes;     buffer.read  (num_of_blocks, &compsizes);

  // Реконструируем data_block[] по прочитанным данным
  FILESIZE arcsize = arcfile.size();
  data_block.setsize (num_of_blocks);
  iterate_array (i, data_block)
  {
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  strlen(compressors[i]) < MAX_COMPRESSOR_STRLEN,  (s,"ERROR: archive structure corrupted (compression method too long)"));
    unarc_sanitize_chars (compressors[i]);   // it may be printed in error messages
    // Solid block should lie inside of the archive file (block_info.pos was already checked by MEMORY_BUFFER::open, so there are no overflows here)
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  offsets[i]>=0 && offsets[i]<=block_info.pos && compsizes[i]>=0 && compsizes[i] <= arcsize-(block_info.pos-offsets[i]),
                                         (s,"ERROR: archive structure corrupted (bad data block position or size)"));
    data_block[i].type       = DATA_BLOCK;
    data_block[i].compressor = compressors[i];
    data_block[i].pos        = block_info.pos - offsets[i];    // Вычислим абсолютный адрес блока в архиве исходя из его смещения относительно блока каталога
    data_block[i].origsize   = 0;               // А оно кому надо?
    data_block[i].compsize   = compsizes[i];
    data_block[i].crc        = 0;               // CRC блоков данных не хранится - это ни к чему
    //printf("datablock %s %d %d\n", data_block[i].compressor, data_block[i].pos, data_block[i].compsize);
  }

  // Посчитаем общее кол-во файлов в этом каталоге и изменим num_of_files[block_num] так, чтобы этот массив можно было использовать для определения файлов, принадлежащих блоку данных block_num
  // (the sum is accumulated in 64 bits and limited by the rest of buffer since every file needs at least one byte there, so it can't overflow)
  FILESIZE total = 0;
  iterate_var (i, num_of_blocks) {
    total += num_of_files[i];
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  num_of_files[i]>=0 && total <= buffer.left(),  (s,"ERROR: archive structure corrupted (bad number of files)"));
    num_of_files[i] = int(total);
  }
  total_files = int(total);

  // Прочитаем имена каталогов, очистим их от "..", и приведём символы-разделители каталогов к принятым на данной платформе
  // (also removes leading path delimiters and drive letters so that no file can be extracted outside of the destination directory)
  buffer.read  (&dirs);      iterate_array(i,dirs)  unarc_sanitize_path(dirs[i]);
  ARRAY <size_t> dirlen (dirs.size);   iterate_array(i,dirs)  dirlen[i] = strlen(dirs[i]);   // computed once, since many files may share the same (long) directory name

  // Прочитаем информацию об отдельных файлах
  buffer.read  (total_files, &name);
  buffer.read  (total_files, &dir_numbers);
  buffer.read  (total_files, &size);
  buffer.read4 (total_files, &time);
  buffer.read1 (total_files, &isdir);
  buffer.read4 (total_files, &crc);

  iterate_var (i, total_files) {
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  dir_numbers[i]>=0 && dir_numbers[i]<dirs.size,  (s,"ERROR: archive structure corrupted (bad directory number)"));
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  size[i]>=0,  (s,"ERROR: archive structure corrupted (bad file size)"));
    unarc_sanitize_path (name[i]);   // filenames normally don't include directories, but malicious archive may contain "../../x" or "/x" here
    // Full name of every file should fit into MY_FILENAME_MAX chars (checked here once so that fullname() can't fail in the middle of extraction)
    CHECK (FREEARC_ERRCODE_BAD_HEADERS,  dirlen[dir_numbers[i]] + 1 + strlen(name[i]) < MY_FILENAME_MAX,  (s,"ERROR: archive structure corrupted (filename too long)"));
  }

  //iterate( total_files, printf("%s %s %d %d\n", dirname(i), name[i], size[i], isdir[i]));
  //printf("%d files\n", total_files);
}

// Полное имя i-го файла
// (buffer[] should have room for at least MY_FILENAME_MAX chars; the length check also guarantees that the name fits into all MYFILE buffers)
FILENAME DIRECTORY_BLOCK::fullname (int i, char buffer[])
{
  size_t dirlen = strlen(dirname(i)),  namelen = strlen(name[i]);
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  dirlen+1+namelen < MY_FILENAME_MAX,  (s,"ERROR: archive structure corrupted (filename too long)"));
  if (dirlen+1+namelen >= MY_FILENAME_MAX)  {buffer[0] = '\0';  return buffer;}   // CHECK may return to the caller in unarc.dll
  strcpy (buffer, dirname(i));
  if (buffer[0] != '\0')  strcat (buffer, STR_PATH_DELIMITER);
  strcat (buffer, name[i]);
  return buffer;
}

