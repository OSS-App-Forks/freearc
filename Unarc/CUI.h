class CUI : public BASEUI
{
private:
  char outdir[MY_FILENAME_MAX*4];  //unicode: utf-8 encoding
  uint64 total_files, total_bytes, total_packed;
public:
  void DisplayHeader (char* header);
  bool ProgressFile  (bool isdir, const char *operation, FILENAME filename, uint64 filesize);
  void EndProgress   ();
  bool AllowProcessing (char cmd, int silent, FILENAME arcname, char* comment, int cmtsize, FILENAME outdir);
  FILENAME GetOutDir();
  char AskOverwrite (FILENAME filename, uint64 size, time_t modified);
  char AskPassword  (char *pwd, int pwdbuf_size);

  void ListHeader (COMMAND &);
  void ListFooter (COMMAND &);
  void ListFiles (DIRECTORY_BLOCK *, COMMAND &);
};

void CUI::DisplayHeader (char* header)
{
  printf ("%s", header);
}

bool CUI::ProgressFile (bool isdir, const char *operation, FILENAME filename, uint64 filesize)
{
  printf (isdir?  "%s %s" STR_PATH_DELIMITER "\n"  :  "%s %s (%.0lf bytes)\n",
          operation, filename, double(filesize));
  return TRUE;
}

void CUI::EndProgress()
{
  printf ("All OK");
}

FILENAME CUI::GetOutDir()
{
  return outdir;
}

// Read a line from stdin into buf (at most size-1 chars, without the trailing newline); the rest of an overlong line is skipped.
// Returns FALSE on EOF/error. Replaces gets(), which can't limit the length of input and was removed from modern C/C++ libraries
static bool cui_read_line (char *buf, int size)
{
  if (size<=0)  return FALSE;
  fflush (stdout);                                        // the prompt may be still buffered (f.e. when stdout isn't a terminal)
  buf[0] = '\0';
  if (fgets (buf, size, stdin) == NULL)  {buf[0] = '\0';  return FALSE;}
  size_t len = strlen(buf);
  if (len>0 && buf[len-1]=='\n')  buf[--len] = '\0';     // the whole line was read
  else {int c;  while ((c=getchar())!='\n' && c!=EOF);}  // drop the rest of overlong line
  if (len>0 && buf[len-1]=='\r')  buf[--len] = '\0';
  return TRUE;
}

bool CUI::AllowProcessing (char cmd, int silent, FILENAME arcname, char* comment, int cmtsize, FILENAME _outdir)
{
  strncopy (outdir, _outdir, sizeof(outdir));
  printf (". %s archive: %s\n",                       // Выведем имя обрабатываемого архива
    cmd=='l'||cmd=='v'? "Listing" : cmd=='t' ? "Testing" : "Extracting", drop_dirname(arcname));
  if (cmtsize>0 && comment)                           // Выведем архивный комментарий
  {
    // The comment comes from the archive: print a NUL-terminated copy of it with neutralized control chars (except for newlines and tabs)
#ifdef FREEARC_WIN
    int len = mymin (cmtsize, MY_FILENAME_MAX*2-1);   // utf8_to_oem() converts the string via a buffer of MY_FILENAME_MAX*2 UTF-16 chars
#else
    int len = cmtsize;
#endif
    char *cmt = (char*) malloc_msg (len+1);
    memcpy (cmt, comment, len);
    cmt[len] = '\0';
    unarc_sanitize_chars (cmt, TRUE);
#ifdef FREEARC_WIN
    utf8_to_oem (cmt, cmt);                           // Convert comment from UTF-8 to OEM encoding before printing
#endif
    printf ("%s\n", cmt);
    free (cmt);
  }

#ifdef FREEARC_SFX
  // В SFX необходимо запросить согласие пользователя перед началом распаковки
  if (!silent)
  {
    char answer[256];
    printf ("Continue extraction (y/n)? ");
    if (!cui_read_line (answer, sizeof(answer)))  answer[0] = '\0';   // EOF means "no"
    if (! (strequ(answer,"y") || strequ(answer,"Y")))
    {
      printf ("Extraction aborted!\n");
      return FALSE;
    }
    printf("\n");
  }
#endif
  return TRUE;
}

char CUI::AskOverwrite (FILENAME filename, uint64 size, time_t modified)
{
  char help[] = "Valid answers: Y - yes, N - no, A - overwrite all, S - skip all, Q - quit\n";
  again: printf ("Overwrite %s ?\n(Y)es / (N)o / (A)lways / (S)kip all / (Q)uit? ", filename);
  char answer[256];
  if (!cui_read_line (answer, sizeof(answer)))  strcpy (answer, "q");   // EOF: nobody can answer, so abort extraction instead of asking forever
  *answer = tolower ((unsigned char) *answer);
  if (strlen(answer)!=1 || !strchr("ynasq", *answer))  {printf ("%s", help);  goto again;}
  if (*answer=='q') {printf ("Extraction aborted\n");  exit(1);}
  return *answer;
}

char CUI::AskPassword  (char *pwd, int pwdbuf_size)
{
  printf("Enter password: ");
  if (!cui_read_line (pwd, pwdbuf_size))  return 'n';   // EOF: give up
  return 'y';
}


/******************************************************************************
** Реализация команды получения листинга архива *******************************
******************************************************************************/
void CUI::ListHeader (COMMAND &command)
{
  if (command.cmd=='l')
      printf ("Date/time                  Size Filename\n"
              "----------------------------------------\n");
  else
      printf ("Date/time              Attr            Size          Packed      CRC Filename\n"
              "-----------------------------------------------------------------------------\n");
  total_files=total_bytes=total_packed=0;
}

void CUI::ListFooter (COMMAND &command)
{
  if (command.cmd=='l')
      printf ("----------------------------------------\n");
  else
      printf ("-----------------------------------------------------------------------------\n");
  printf ("%.0lf files, %.0lf bytes, %.0lf compressed\n", double(total_files), double(total_bytes), double(total_packed));
}

void CUI::ListFiles (DIRECTORY_BLOCK *dirblock, COMMAND &command)
{
  int  b=0;                // current_data_block
  bool Encrypted = FALSE;  // текущий солид-блок зашифрован?
  uint64 packed=0;
  iterate_var (i, dirblock->total_files) {
    // Увеличим номер солид-блока если мы вышли за последний принадлежащий ему файл
    // ("while" since blocks may contain no files at all)
    while (b < dirblock->num_of_blocks-1  &&  i >= dirblock->block_end(b))
      b++;
    // Если это первый файл в солид-блоке - соберём block-related информацию
    if (i == dirblock->block_start(b))
    { // Запишем на первый файл в блоке весь его упакованный размер
      packed = dirblock->data_block[b].compsize;
      // Запомним информацию о солид-блоке для использования её со всеми файлами из этого солид-блока
      char *c = dirblock->data_block[b].compressor;
      Encrypted = strstr (c, "+aes-")!=NULL || strstr (c, "+serpent-")!=NULL || strstr (c, "+blowfish-")!=NULL || strstr (c, "+twofish-")!=NULL;
    }


    if (command.accept_file (dirblock, i)) { //   Если этот файл требуется обработать
      unsigned long long filesize = dirblock->size[i];
      char timestr[100];  FormatDateTime (timestr, 100, dirblock->time[i]);

      if (command.cmd=='l')
          printf (dirblock->isdir[i]? "%s       -dir-" : "%s %11.0lf", timestr, double(filesize));
      else
          printf ("%s %s %15.0lf %15.0lf %08x", timestr, dirblock->isdir[i]? ".D.....":".......", double(filesize), double(packed), dirblock->crc[i]);
      printf ("%c", Encrypted? '*':' ');

      // Print filename using console encoding
      static char filename[MY_FILENAME_MAX*4];
      dirblock->fullname (i, filename);
      static MYFILE file;  file.setname (filename);
      printf ("%s\n", file.displayname());

      total_files++;
      total_bytes  += filesize;
      total_packed += packed;    packed = 0;
    }
  }
}
