/******************************************************************************
** Процесс выполнения команды *************************************************
******************************************************************************/
class PROCESS
{
public:
  COMMAND *cmd;            // Выполняемая команда
  BASEUI  *UI;
  ARCHIVE arcinfo;

  // Переменные, отражающие состояние процесса чтения входных данных
  MYFILE *infile;          // Файл архива, из которого идёт чтение
  FILESIZE bytes_left;     // Кол-во байт, которое осталось прочитать до исчерпания упакованных данных этого солид-блока

  // Переменные, отражающие состояние процесса записи распакованных данных
  DIRECTORY_BLOCK *dir;     // Каталог, которому принадлежат распаковываемые файлы
  int curfile;              //   Номер в каталоге текущего распаковываемого файла
  BOOL included;            //   Текущий файл включён в обработку или мы просто пропускаем его?
  int extractUntil;         //   Номер последнего файла, который нужно извлечь из этого солид-блока
  MYFILE outfile;           // Файл, извлекаемый из архива
  MYFILE auxfile;           // Вспомогательная переменная для хранения имени файла в том виде как оно выводится на экран
  char fullname[MY_FILENAME_MAX*4]; // Полное имя распаковываемого сейчас файла
  FILESIZE bytes_to_write;  // Сколько байт в текущем файле осталось записать
  FILESIZE writtenBytes;    // Сколько байт всего было распаковано в текущем архиве
  FILESIZE archive_pos;     // Текущая позиция в архиве
  CRC crc;                  // CRC данных, записанных в файл
  bool decompressing;       // Decompress() is running, i.e. we may be called back by the decompressor (see UnarcQuit() in unarcdll.cpp)
  enum PASS {FIRST_PASS, SECOND_PASS};  // Первый/второй проход по солид-блоку (первый - распаковка каталогов и пустых файлов, второй - всех остальных)

  // Методы
  bool outfile_open (PASS pass);                         // Открыть очередной выходной файл и напечатать сообщение о его распаковке
  bool outfile_write (void *buf, int size);              // Записать данные в выходной файл
  bool outfile_close();                                  // Закрыть выходной файл
  int  DecompressCallback (const char *what, void *buf, int size);  // Callback-функция чтения/записи для распаковщика

  // Если алгоритм сжатия включает алгоритм(ы) шифрования, то добавляет к ним информацию о пароле
  char *GenerateDecryption (char *compressor, char *new_compressor);

  // Распаковать или протестировать файлы из солид-блока с номером block_num каталога dirblock
  void ExtractFiles (DIRECTORY_BLOCK *dirblock, int block_num);

  // Получить информацию об архиве
  PROCESS (COMMAND* _cmd, BASEUI* _UI, uint64 &total_files, uint64 &origsize, uint64 &compsize);

  // Читает структуру архива и вызывает в зависимости от выполняемой команды
  // ListFiles для каждого блока каталога или ExtractFiles для каждого солид-блока
  PROCESS(COMMAND* _cmd, BASEUI* _UI);
  void OpenArchive();

  // Процедура экстренного выхода
  bool quit (int errcode, char* errmsg);

  // Forget about this object, so emergency exit procedures will not try to use it after destruction
  ~PROCESS();
} *CurrentProcess;

PROCESS::~PROCESS()  {if (CurrentProcess == this)  CurrentProcess = NULL;}


/*************************************************************************************************
** Нижеследующие процедуры предоставляют абстрактные средства работы с текущим выходным файлом, **
** скрывающие такие детали, как различия команд e/x/t, различие между каталогами и файлами,     **
** и то, что часть файлов может быть исключена из обработки                                     **
*************************************************************************************************/

// Открыть очередной выходной файл и напечатать сообщение о его распаковке
bool PROCESS::outfile_open (PASS pass)
{
  crc = INIT_CRC;
  bytes_to_write = dir->size[curfile];
  if ((pass==SECOND_PASS && bytes_to_write==0)  ||  !cmd->ok)
    {included = FALSE;  return cmd->ok;}  // Directories and empty files were extracted in first pass; don't create outfile if we are in the process of aborting extraction
  included = cmd->accept_file (dir, curfile);
  // Имя выходного файла (помимо каталога, указанного в -dp)
  char *xname = cmd->cmd=='e'? dir->name[curfile]
                             : dir->fullname (curfile, fullname);
  // Strip the -ap directory. accept_file() guarantees that included files are placed inside of it,
  // but excluded files may be placed elsewhere and have shorter names, so never move the pointer past the end of the name
  if (cmd->cmd!='e'  &&  !strequ(cmd->arc_base_dir,"")) {
    size_t baselen = strlen (cmd->arc_base_dir);
    if (strlen(xname) >= baselen)  xname += baselen + (xname[baselen]? 1 : 0);
  }
  while (*xname && is_path_char(*xname))  xname++;   // the name should always be relative to the output directory (stripping -ap from "a//b" leaves "/b")
  // The name should fit into the MYFILE buffers together with the -dp directory, and shouldn't escape from the output directory
  // (names were already sanitized when the directory block was read, so the second check is just a safety net)
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  (outfile.utf8lastname - outfile.utf8name) + strlen(xname) < MY_FILENAME_MAX,  (s,"ERROR: filename too long"));
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  !included || cmd->cmd=='t' || unarc_is_safe_path(xname),  (s,"ERROR: unsafe filename %s in archive", xname));
  if (!cmd->ok)  {included = FALSE;  return cmd->ok;}   // CHECK in unarc.dll returns to the caller (when called from decompression callback), so don't go on after a failed check
  outfile.setname (xname);

  if (included && cmd->cmd!='t') {
    if (dir->isdir[curfile])
      {if (cmd->cmd!='e')  BuildPathTo (outfile.filename), create_dir (outfile.filename);}
    else
      {bool outfile_exists = outfile.exists();
       if (outfile_exists)
       {
         if (cmd->no)  included = FALSE;
         else if (!cmd->yes)
         {
           char answer = UI->AskOverwrite (outfile.displayname(), dir->size[curfile], dir->time[curfile]);
           switch (answer)
           {
             case 'y': break;
             case 'n': included = FALSE;  break;
             case 'a': cmd->yes = TRUE;   break;
             case 's': cmd->no  = TRUE;   included = FALSE;  break;
             case 'q': return quit(FREEARC_ERRCODE_OPERATION_TERMINATED, "");
           }
         }
       }
       if (included)  {if(outfile_exists)  outfile.remove_readonly_attrib();  outfile.open (WRITE_MODE);}
      }
  }

  if (pass==FIRST_PASS || dir->size[curfile]>0)   // Не писать повторно о распаковке каталогов/пустых файлов
    if (!(dir->isdir[curfile] && cmd->cmd!='x'))  // Не сообщать о тестировании каталогов ;)
    {
      auxfile.setname (dir->fullname (curfile, fullname));
      if (!UI->ProgressFile (dir->isdir[curfile], included? (cmd->cmd=='t'? "Testing":"Extracting"):"Skipping", auxfile.displayname(), bytes_to_write))
        return quit(FREEARC_ERRCODE_OPERATION_TERMINATED, "");
    }

  return cmd->ok;
}

// Записать данные в выходной файл
bool PROCESS::outfile_write (void *buf, int size)
{
  if (!cmd->ok)
    return cmd->ok;  // quickly return if we are in the process of aborting extraction
  crc = UpdateCRC (buf, size, crc);
  if (included && cmd->cmd!='t' && size)
    outfile.write(buf,size);
  if (!UI->ProgressWrite (writtenBytes += size))
    return quit(FREEARC_ERRCODE_OPERATION_TERMINATED, "");
  return cmd->ok;
}

// Закрыть выходной файл
bool PROCESS::outfile_close()
{
  if (!cmd->ok)
    return cmd->ok;  // quickly return if we are in the process of aborting extraction
  if (included)
  {
    CHECK (FREEARC_ERRCODE_BAD_CRC,  (crc^INIT_CRC) == dir->crc[curfile],  (s,"ERROR: file %s failed CRC check", outfile.utf8name));
    if (!cmd->ok)  {included = FALSE;  return cmd->ok;}   // see outfile_open()
    if (cmd->cmd!='t')                     // Testing doesn't create any files, so don't touch file with the same name in the current directory
    {
      if (!dir->isdir[curfile])
        outfile.close();
      if (!dir->isdir[curfile] || cmd->cmd!='e')   // directories aren't created by 'e'
        outfile.SetFileDateTime (dir->time[curfile]);
    }
  }
  included = FALSE;
  return cmd->ok;
}


/******************************************************************************
** Реализация команд распаковки и тестирования архивов ************************
******************************************************************************/

// Callback-функция чтения/записи для распаковщика
int PROCESS::DecompressCallback (const char *what, void *buf, int size)
{
  if (strequ (what, "read")) {
    if (size<0)  return FREEARC_ERRCODE_BAD_COMPRESSED_DATA;    // negative size would turn into a huge read() request
    if (size==0 || bytes_left<=0)  return 0;
    int read_bytes = int (mymin (bytes_left, FILESIZE(size)));
    if (!UI->ProgressRead (archive_pos))  {quit(FREEARC_ERRCODE_OPERATION_TERMINATED, ""); return FREEARC_ERRCODE_OPERATION_TERMINATED;}
    int len = infile->tryRead (buf, read_bytes);
    if (len>0)  bytes_left -= len,  archive_pos += len;
    return len;

  } else if (strequ (what, "write")) {
    int origsize = size;
    if (curfile > extractUntil)  return FREEARC_ERRCODE_NO_MORE_DATA_REQUIRED;   // Нам попался тупой распаковщик, не способный завершить распаковку по требованию :(
    while (size>0) {
      int n = mymin (bytes_to_write, size);   // Записываем сколько осталось до конца файла или сколько осталось данных в буфере - смотря что меньше
      if (!outfile_write (buf,n))        return FREEARC_ERRCODE_OPERATION_TERMINATED;
      bytes_to_write -= n;
      if (bytes_to_write==0) {                // Если файл записан до конца - перейдём к следующему
        if (!outfile_close())            return FREEARC_ERRCODE_OPERATION_TERMINATED;
        if (++curfile > extractUntil)    return FREEARC_ERRCODE_NO_MORE_DATA_REQUIRED;   // Если все файлы, которые мы должны распаковать из этого блока, уже извлечены, то попросить распаковщик завершить распаковку
        if (!outfile_open(SECOND_PASS))  return FREEARC_ERRCODE_OPERATION_TERMINATED;
      }
      buf=(uint8*)buf+n; size-=n;
    }
    return origsize;     // Сигнализировать успешную запись и попросить продолжить распаковку

  } else return FREEARC_ERRCODE_NOT_IMPLEMENTED;
}



// Insert "tempfile" into compressors chain where required
// При этом производятся достаточно хитроумные манипуляции чтобы REP и другие алгоритмы с SparseDecompression
//   (способные разбивать память для распаковки на небольшие блоки) ограничивались лишь общим объёмом памяти, а остальные алгоритмы -
//   размером наибольшего НЕПРЕРЫВНОГО свободного блока. В частности, GetTotalMemoryToAlloc() игнорирует блоки размером меньше 10 мб.
//   Но гарантий надёжной работы этого алгоритма всё равно нет. В большинстве случаев он будет работать оптимально.
char *InsertTempfile (char *compressor, COMMAND* cmd)
{
  // noLimitMem отключает весь этот механизм, оставляя ответственность на пользователе
  if (cmd->noLimitMem)
    return NULL;
  // The compressor string comes from the archive; the code below works with fixed-size buffers, so just leave overlong strings alone
  if (strlen(compressor) >= MAX_COMPRESSOR_STRLEN)
    return NULL;

  char *c = (compressor = strdup_msg(compressor));
  char *BUFFERING = "tempfile";
  char PLUS[] = {COMPRESSION_METHODS_DELIMITER, '\0'};

  // Разобьём компрессор на отдельные алгоритмы и посчитаем расход памяти
  CMETHOD        cm[MAX_METHODS_IN_COMPRESSOR];
  LongMemSize  memi[MAX_METHODS_IN_COMPRESSOR];
  bool        solid[MAX_METHODS_IN_COMPRESSOR];
  bool      barrier[MAX_METHODS_IN_COMPRESSOR];
  int N = split (compressor, COMPRESSION_METHODS_DELIMITER, cm, MAX_METHODS_IN_COMPRESSOR);
  LongMemSize mem = 0, block = 0;
  for (int i=0; i<N; i++)
  {
    COMPRESSION_METHOD *method = ParseCompressionMethod (cm[i]);
    if (!method)  goto abort;
    mem += memi[i] = method->GetDecompressionMem();
    solid[i] = !method->is("SparseDecompression?");
    if (solid[i])  block += memi[i];
    barrier[i] = method->is("MemoryBarrierDecompression?");
    if (barrier[i])  mem = block = memi[i] = 0;
    delete method;   // allocated by operator new in ParseCompressionMethod()
  }

  {
    // Maximum memory allowed to use and largest contiguous memory block
    LongMemSize maxmem    =  cmd->limitMem?  cmd->limitMem  :  mymin (GetPhysicalMemory()/4*3, GetTotalMemoryToAlloc()-30*mb);
    LongMemSize maxblock  =  cmd->limitMem?  cmd->limitMem  :  GetMaxBlockToAlloc();

    // If memreqs are too large - add "tempfile" between methods
    if (mem > maxmem  ||  block > maxblock)
    {
      // The new compressor string is limited to MAX_COMPRESSOR_STRLEN chars (as any other compressor string); if it doesn't fit, we just keep the original compressor
      compressor = (char*) malloc_msg (MAX_COMPRESSOR_STRLEN);
      strcpy(compressor, "");
      size_t len = 0;   // == strlen(compressor)
      mem = block = 0;

      for (int i=0; i<N; i++)
      {
        // Limit i'th compression method if it needs too much memory (by reducing number of threads so we don't lose compatibility)
        char new_method[MAX_COMPRESSOR_STRLEN*2];   // a lot of headroom since ShowCompressionMethod() of some methods (f.e. encryption) may produce more than MAX_METHOD_STRLEN chars
        LongMemSize maxi  =  solid[i]? maxblock:maxmem;

        if (!barrier[i]  &&  memi[i] > maxi) {
          if (LimitDecompressionMem (cm[i], maxi, new_method) != FREEARC_OK)  {free(compressor); goto abort;}
          memi[i] = GetDecompressionMem(new_method);
        } else
          strcpy (new_method, cm[i]);   // strlen(cm[i]) < MAX_COMPRESSOR_STRLEN since it's a part of the original compressor string

        // If total memreqs of methods after last barrier >maxmem (or total reqs of methods requiring solid memory blocks >maxblock),
        //   then add one more tempfile occurence
        bool add_tempfile  =  (mem>0 && memi[i]>0 && (mem+memi[i]>maxmem || (solid[i] && block+memi[i]>maxblock)));
        size_t add_len  =  (add_tempfile? strlen(BUFFERING)+strlen(PLUS) : 0)  +  strlen(new_method)+strlen(PLUS);
        if (len+add_len >= MAX_COMPRESSOR_STRLEN)  {free(compressor); goto abort;}
        len += add_len;
        if (add_tempfile)
        {
          strcat (compressor, BUFFERING);
          strcat (compressor, PLUS);
          mem = block = 0;
        }
        strcat (compressor, new_method);
        strcat (compressor, PLUS);

        mem += memi[i];
        if (solid[i])  block += memi[i];
        if (barrier[i])  mem = block = 0;
      }
      free(c);  // we can't free c earlier since its space used by cm[i]
      last_char(compressor) = '\0';   // remove superfluous '+'
      return compressor;
    }
  }

abort:
  free(c);
  return NULL;
}



// Если алгоритм сжатия включает алгоритм(ы) шифрования, то добавляет к ним информацию о пароле
#ifndef MAX_PBKDF2_ITERATIONS
#define MAX_PBKDF2_ITERATIONS 10000000   /* Upper limit for the number of PKCS5#2 iterations read from the archive (FreeArc uses 1000 by default); protects against endless key generation */
#endif
#ifdef UNARC_DECRYPTION
// Reject key sizes and numbers of rounds that the ciphers registered in C_Encryption.cpp (aes, blowfish, serpent, twofish) don't
// support, before any key is generated. C_Encryption.cpp now checks them too, but the original codec code didn't: its AES-CTR code
// (Aes_SetKey_Enc) overran the key schedule for keys other than 16/24/32 bytes, and a failed LibTomCrypt cipher setup was ignored,
// leaving the cipher state uninitialized. keySize is in bytes; rounds==0 means the default number of rounds
static bool valid_cipher_params (const char *method, int keySize, int rounds)
{
  bool std_key = (keySize==16 || keySize==24 || keySize==32);
  if (start_with (method, "blowfish"))  return keySize>=8 && keySize<=56 && (rounds==0 || rounds==16);
  if (start_with (method, "twofish"))   return std_key && (rounds==0 || rounds==16);
  if (start_with (method, "serpent"))   return keySize>=16 && keySize<=32;            // serpent_setup() ignores the number of rounds
  return std_key && (rounds==0 || rounds==10+(keySize/8-2)*2);                       // aes
}
#endif
char *PROCESS::GenerateDecryption (char *compressor, char *new_compressor)
{
#ifndef UNARC_DECRYPTION
  return compressor;
#else
  // The compressor string comes from the archive; compressorIsEncrypted() and the code below use buffers of MAX_COMPRESSOR_STRLEN chars
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  strlen(compressor) < MAX_COMPRESSOR_STRLEN,  (s,"ERROR: archive structure corrupted (compression method too long)"));
  if (!compressorIsEncrypted(compressor))                                     // Быстро выйдем если в алгоритм не входят методы шифрования
    return compressor;

  char new_method_buf[MAX_COMPRESSOR_STRLEN], *new_method = new_method_buf;   // Буфер для записи вновь сконструированных методов шифрования (с ключом)

  // Разобьём компрессор на отдельные алгоритмы
  CMETHOD cm[MAX_METHODS_IN_COMPRESSOR];
  int N = split (compressor, COMPRESSION_METHODS_DELIMITER, cm, MAX_METHODS_IN_COMPRESSOR);
  for (int i=0; i<N; i++)
  {
    CMETHOD method = cm[i];
    // Eсли ответ положительный - это метод шифрования
    if (CompressionService(method, "encryption?", 0, NULL, NULL) > 0)
    {
      // Вычислим ключ шифрования согласно PKCS5#2, используя пароль+соль
      // (all the encryption parameters come from the archive and are checked here: salt[], checkCode[], key_and_checkCode[] and keyParam[] are fixed-size buffers)
      int keySize = CompressionService(method, "keySize", 0, NULL, NULL),     // Длина ключа (определяется методом сжатия)
          error = 0;
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  keySize>0 && keySize<=MAXKEYSIZE,  (s,"ERROR: archive structure corrupted (bad encryption key size)"));

      CPARAM param[MAX_PARAMETERS];
      int paramcnt = split (method, COMPRESSION_METHOD_PARAMETERS_DELIMITER, param, MAX_PARAMETERS-1);
      int rounds = 0;                                                         // the codec uses the last "r" parameter
      for (CPARAM *p=param+1; *p; p++)
        if (**p=='r')  rounds = parseInt (*p+1, &error);
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  paramcnt < MAX_PARAMETERS-2  &&  !error  &&  valid_cipher_params (param[0], keySize, rounds),   // (paramcnt: all the parameters were split, as in the codec)
                                           (s,"ERROR: archive structure corrupted (unsupported encryption parameters)"));

      char *saltStr          = search_param(param+1, "s");                    // Соль
      char *checkCodeStr     = search_param(param+1, "c");                    // Код, используемый доля проверки правильности пароля
      char *numIterationsStr = search_param(param+1, "n");                    // Количество итераций PKCS5#2
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  saltStr && checkCodeStr && numIterationsStr  &&  strlen(saltStr) <= 2*MAXKEYSIZE  &&  strlen(checkCodeStr) <= 2*MAXKEYSIZE,
                                           (s,"ERROR: archive structure corrupted (bad encryption parameters)"));

      int   saltSize = strlen(saltStr) / 2;
      BYTE  salt[MAXKEYSIZE];  decode16 (saltStr, salt);

      int   checkCodeSize = strlen(checkCodeStr) / 2;
      BYTE  checkCode[MAXKEYSIZE];  decode16 (checkCodeStr, checkCode);

      int   numIterations    = parseInt(numIterationsStr, &error);
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  !error && numIterations>0 && numIterations<=MAX_PBKDF2_ITERATIONS,  (s,"ERROR: archive structure corrupted (bad encryption parameters)"));

      BYTE  key_and_checkCode[MAXKEYSIZE*2];

retry:Pbkdf2Hmac ((BYTE*) cmd->pwd, strlen(cmd->pwd), salt, saltSize, numIterations, key_and_checkCode, keySize+checkCodeSize);

      if (memcmp (key_and_checkCode+keySize, checkCode, checkCodeSize))       // Проверочный код не совпал - ошибка в пароле!
      {
        char answer = UI->AskPassword (cmd->pwd, PASSWORDBUF_SIZE);
        switch (answer)
        {
          case 'y': goto retry;
          case 'n': break;
          case 'q': quit(FREEARC_ERRCODE_OPERATION_TERMINATED, "");
        }
        CHECK (FREEARC_ERRCODE_BAD_PASSWORD,  FALSE,  (s,"ERROR: wrong password"));
      }

      // Добавим ключ в запись алгоритма шифрования
      char keyParam[MAXKEYSIZE*2+2];        // Строка для шестнадцатеричной записи ключа плюс "k" в начале и '\0' в конце
      keyParam[0] = 'k';
      encode16(key_and_checkCode, keySize, keyParam+1);
      param[paramcnt++] = keyParam;
      param[paramcnt++] = NULL;

      // Пересоберём метод шифрования с добавлением ключа
      // (first check that it fits into the rest of new_method_buf: join() silently truncates the result, and overflows the buffer when no space is left at all)
      size_t method_len = 0;  for (CPARAM *p=param; *p; p++)  method_len += strlen(*p)+1;
      CHECK (FREEARC_ERRCODE_BAD_HEADERS,  method_len <= size_t(endof(new_method_buf)-new_method),  (s,"ERROR: archive structure corrupted (compression method too long)"));
      join (param, COMPRESSION_METHOD_PARAMETERS_DELIMITER, new_method, endof(new_method_buf)-new_method);
      cm[i] = new_method;
      new_method += strlen(new_method)+1;   // Переместим указатель на первый свободный байт в буфере new_method_buf
    }
  }

  // Пересоберём алгоритм с обновлёнными описаниями методов шифрования
  // (new_compressor has room for MAX_COMPRESSOR_STRLEN chars; a truncated compressor string would mean a damaged key)
  size_t compressor_len = 0;  for (CMETHOD *p=cm; *p; p++)  compressor_len += strlen(*p)+1;
  CHECK (FREEARC_ERRCODE_BAD_HEADERS,  compressor_len <= MAX_COMPRESSOR_STRLEN,  (s,"ERROR: archive structure corrupted (compression method too long)"));
  join (cm, COMPRESSION_METHODS_DELIMITER, new_compressor, MAX_COMPRESSOR_STRLEN);
  return new_compressor;
#endif //UNARC_DECRYPTION
}

char* global_GenerateDecryption (char* compressor, char* new_compressor, void* auxdata)
{
  return ((PROCESS*)auxdata) -> GenerateDecryption (compressor, new_compressor);
}

int global_callback (const char *what, void *buf, int size, void *auxdata)
{
  return ((PROCESS*)auxdata) -> DecompressCallback (what, buf, size);
}

// Распаковать или протестировать файлы из солид-блока с номером block_num каталога dirblock
void PROCESS::ExtractFiles (DIRECTORY_BLOCK *dirblock, int block_num)
{
  dir = dirblock;
  BLOCK& data_block (dirblock->data_block [block_num]);
  extractUntil = -1;                     // В эту переменную будет записан номер последнего файла в солид-блоке, который нужно обработать
  // Переберём все файлы в этом блоке
  for (curfile = dirblock->block_start(block_num); curfile < dirblock->block_end(block_num); curfile++) {
    if (cmd->accept_file (dirblock, curfile))    // Если этот файл требуется обработать
    {
      if (dir->size[curfile]==0) {               //   то если это каталог или пустой файл - сделаем это сразу
        if (!outfile_open (FIRST_PASS))  return;
        if (!outfile_close())            return;}
      else
        extractUntil = curfile;                  //   а иначе - запомним, что нужно распаковать блок как минимум до этого файла
    }
  }
  if (extractUntil >= 0) {                       // Если в этом блоке нашлось что распаковывать - значит, распакуем! :)
    infile = &dirblock->arcfile;                 //   Архивный файл
    infile->seek (archive_pos = data_block.pos); //   Начало данных солид-блока в архиве
    bytes_left = data_block.compsize;            //   Размер упакованных данных в солид-блоке
    curfile = dirblock->block_start (block_num); // Номер первого файла в этом солид-блоке
    if (!outfile_open (SECOND_PASS))  return;    // Откроем первый выходной файл
    char *compressor1 = InsertTempfile (data_block.compressor, cmd);  // Добавим "tempfile" между компрессорами если не хватает памяти для распаковки
    char compressor2_buf[MAX_COMPRESSOR_STRLEN];
    char *compressor2 = GenerateDecryption(compressor1? compressor1 : data_block.compressor, compressor2_buf);
    decompressing = TRUE;
    int result = Decompress (compressor2, global_callback, this);
    decompressing = FALSE;
    CHECK (result,  result!=FREEARC_ERRCODE_INVALID_COMPRESSOR,  (s,"ERROR: unsupported compression method %s", data_block.compressor));
    CHECK (result,  result>=0 || result==FREEARC_ERRCODE_NO_MORE_DATA_REQUIRED,  (s,"ERROR: archive data corrupted (decompression fails)"));
    if (compressor1!=data_block.compressor)  free (compressor1);
    if (!outfile_close())  return;               // Закроем последний выходной файл
    // Decompressor has finished but some files that should be extracted weren't written completely - the solid block is truncated or damaged
    // (without this check, files that are skipped at this moment will be silently left unextracted)
    CHECK (FREEARC_ERRCODE_BAD_COMPRESSED_DATA,  curfile > extractUntil,  (s,"ERROR: archive data corrupted (unexpected end of compressed data)"));
  }
}


/******************************************************************************
** Получить информацию об архиве **********************************************
******************************************************************************/

PROCESS::PROCESS (COMMAND* _cmd, BASEUI* _UI, uint64 &total_files, uint64 &origsize, uint64 &compsize) : cmd(_cmd), UI(_UI)
{
  CurrentProcess = this;
  included = FALSE;  decompressing = FALSE;
  SetCompressionThreads (GetProcessorsCount());
  OpenArchive();                                                      // Откроем файл архива и прочитаем структуру архива
  total_files = origsize = compsize = 0;

  iterate_array (i, arcinfo.control_blocks_descriptors) {             // Переберём все служебные блоки в архиве...
    BLOCK& block_descriptor = arcinfo.control_blocks_descriptors[i];
    if (block_descriptor.type == DIR_BLOCK) {                         // ... и отберём из них блоки каталога
      DIRECTORY_BLOCK dirblock (arcinfo, block_descriptor,           // Прочитаем блок каталога
                                global_GenerateDecryption, this);
      iterate_var (i, dirblock.total_files)                           // Переберём все файлы в каталоге
      	origsize += dirblock.size[i];
      iterate_array (i, dirblock.data_block)                          // Переберём все солид-блоки в каталоге
      	compsize += dirblock.data_block[i].compsize;
      total_files += dirblock.total_files;
    }
  }
  arcinfo.arcfile.tryClose();
}


/******************************************************************************
** Головная процедура выполнения команды над архивом **************************
******************************************************************************/

// Откроем файл архива и прочитаем структуру архива
// Для SFX пробует соответствующий .arc файл если SFX-модуль не содержит архива
void PROCESS::OpenArchive()
{
#ifdef FREEARC_SFX
  SET_JMP_POINT_GOTO(try_arc);
try_exe:
#endif
  arcinfo.arcfile.open (cmd->arcname, READ_MODE);            // Откроем файл архива
  arcinfo.read_structure (global_GenerateDecryption, this);  // Прочитаем структуру архива
#ifdef FREEARC_SFX
  RESET_JMP_POINT();
  return;

try_arc:                                                     // Откроем файл с тем же именем что SFX, но расширением .arc
  SET_JMP_POINT_GOTO(try_exe);                               // При ошибке с .arc снова попытаемся открыть .exe чтобы вывести сообщение об ошибке с .exe
  arcinfo.arcfile.setname (cmd->arcname);
  arcinfo.arcfile.change_executable_ext (FREEARC_FILE_EXTENSION);
  arcinfo.arcfile.open (READ_MODE);
  arcinfo.read_structure (global_GenerateDecryption, this);
  RESET_JMP_POINT();
#endif
}


// Читает структуру архива и вызывает в зависимости от выполняемой команды
// ListFiles для каждого блока каталога или ExtractFiles для каждого солид-блока
PROCESS::PROCESS (COMMAND* _cmd, BASEUI* _UI) : cmd(_cmd), UI(_UI)
{
  CurrentProcess = this;
  included = FALSE;  decompressing = FALSE;
  cmd->Prepare();
  OpenArchive();                                                      // Откроем файл архива и прочитаем структуру архива

  // Выведем заголовок операции на экран и запросим у пользователя разрешение на распаковку SFX
  if (!UI->AllowProcessing (cmd->cmd, cmd->silent, MYFILE(cmd->arcname).displayname(), arcinfo.arcComment.data, arcinfo.arcComment.size, cmd->outpath.utf8name)) {
    cmd->ok = FALSE;  return;
  }
  if (cmd->cmd!='t')       outfile.SetBaseDir (UI->GetOutDir());

  writtenBytes = 0;
  if (cmd->list_cmd())     UI->ListHeader (*cmd);
  else                     {if (!UI->BeginProgress (arcinfo.arcfile.size()))   return;}
  iterate_array (i, arcinfo.control_blocks_descriptors) {             // Переберём все служебные блоки в архиве...
    BLOCK& block_descriptor = arcinfo.control_blocks_descriptors[i];
    if (block_descriptor.type == DIR_BLOCK) {                         // ... и отберём из них блоки каталога
      DIRECTORY_BLOCK dirblock (arcinfo, block_descriptor,            // Прочитаем блок каталога
                                global_GenerateDecryption, this);
      if (cmd->list_cmd())                                            // Если это команда получения листинга
        UI->ListFiles (&dirblock, *cmd);                              //   то выполним её
      else
        iterate_array (i, dirblock.data_block)                        //   иначе - переберём все солид-блоки в каталоге
          ExtractFiles (&dirblock, i);                                //     и для каждого из них выполним процедуру тестирования/распаковки
    }
  }
  if (cmd->list_cmd())  UI->ListFooter (*cmd);
  else                  UI->EndProgress (cmd);
  arcinfo.arcfile.tryClose();
}


// Процедура экстренного прекращения работы (для exe) или экстренного выхода (для dll)
bool PROCESS::quit (int errcode, char* errmsg)
{
  cmd->ok = FALSE;
  // Close and remove the partially extracted file. MYFILE::close() isn't used since it may fail a CHECK and get us here again
  if (outfile.isopen())  ::close(outfile.handle), outfile.handle = -1, outfile.remove(), included = FALSE;
#ifndef FREEARC_LIBRARY
  arcinfo.arcfile.tryClose();
  compressionLib_cleanup();
#endif
  UI->Abort (cmd, errcode, errmsg);
  return cmd->ok;
}


